// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum MeaningLimit {
    static let key = "meaningMatchLimit"
    static let options = [10, 25, 50, 100, 200]
    static func value(_ raw: Int) -> Int { options.contains(raw) ? raw : 50 }
    static var current: Int { value(UserDefaults.standard.integer(forKey: key)) }
}

/// Cache only search terms for the current folder session. Never modify originals or create sidecars.
actor ReferenceSearch {
    private var cached = [URL: String]()
    private let analyze: @Sendable (URL) -> String

    init(analyze: @escaping @Sendable (URL) -> String = { ReferenceSearch.describe($0) }) {
        self.analyze = analyze
    }

    private static func describe(_ url: URL) -> String {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1024
                  ] as CFDictionary) else { return "" }
            let labels = VNClassifyImageRequest()
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .fast
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([labels])
            if !Task.isCancelled { try? handler.perform([text]) }
            let tags = (labels.results ?? []).filter { $0.confidence >= 0.2 }.prefix(12)
                .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
            let words = (text.results ?? []).prefix(40).compactMap { $0.topCandidates(1).first?.string }
            return String((tags + words).joined(separator: " ").prefix(2048))
        }
    }

    func terms(for items: [ReferenceItem], root: URL, progress: @MainActor @Sendable (Int, Int, [URL]) -> Void,
               query: String) async throws -> [URL: String] {
        let base = root.resolvingSymlinksInPath().pathComponents
        let images = items.filter { UTType(filenameExtension: $0.id.pathExtension)?.conforms(to: .image) == true }
        var hits = [URL]()
        var matches = [URL: String]()
        for (index, item) in images.enumerated() {
            try Task.checkCancellation()
            let url = item.id
            if cached[url] == nil, url.resolvingSymlinksInPath().pathComponents.starts(with: base) {
                let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                                             .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
                if info?.isRegularFile == true, info?.isSymbolicLink == false,
                   info?.isUbiquitousItem != true || info?.ubiquitousItemDownloadingStatus == .current ||
                   info?.ubiquitousItemDownloadingStatus == .downloaded {
                    let value = analyze(url)
                    try Task.checkCancellation()
                    cached[url] = value
                }
            }
            if let value = cached[url], !value.isEmpty {
                matches[url] = value
                if value.localizedCaseInsensitiveContains(query) { hits.append(url) }
            }
            if index == 0 || (index + 1).isMultiple(of: 12) || index + 1 == images.count {
                await progress(index + 1, images.count, hits)
                hits.removeAll(keepingCapacity: true)
            }
        }
        return matches
    }
}
