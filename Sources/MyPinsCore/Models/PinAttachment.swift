// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import UniformTypeIdentifiers
import AVFoundation
import ImageIO

public struct PinAttachment: Sendable {
    public let data: Data
    public let mimeType: String
    public let kind: MediaKind
    public let filename: String?
    public var createdAt: Date?

    public init(data: Data, mimeType: String, kind: MediaKind = .image, filename: String? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.kind = kind
        self.filename = filename
    }

    public static func load(from file: URL) throws -> Self {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let resource = try file.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey, .creationDateKey])
        guard resource.isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
        let type = resource.contentType ?? .data
        let kind: MediaKind
        if type.conforms(to: .image) {
            kind = .image
        } else if type.conforms(to: .movie) {
            kind = .video
        } else if type.conforms(to: .audio) {
            kind = .audio
        } else {
            kind = .document
        }
        var result = Self(
            data: try Data(contentsOf: file),
            mimeType: type.preferredMIMEType ?? "application/octet-stream",
            kind: kind,
            filename: file.lastPathComponent
        )
        result.createdAt = resource.creationDate
        if kind == .image {
            result.createdAt = Self.photoDate(result.data) ?? result.createdAt
        }
        return result
    }

    static func duration(at file: URL) async -> Double? {
        guard file.isFileURL, let time = try? await AVURLAsset(url: file).load(.duration),
              time.seconds.isFinite, time.seconds > 0 else { return nil }
        return time.seconds
    }

    static func photoDate(_ data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let exif = values[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let raw = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String else { return nil }
        return photoDate(original: raw, offset: exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String)
    }

    static func photoDate(original: String, offset: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.isLenient = false
        // A camera without an offset records a wall-clock time. Use a stable
        // zone so the same file sorts consistently on Macs and phones.
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if let offset, offset.range(of: #"^[+-](?:0[0-9]|1[0-4]):[0-5][0-9]$"#, options: .regularExpression) != nil {
            formatter.dateFormat += "XXXXX"
            if let timestamp = formatter.date(from: original + offset) { return timestamp }
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        }
        return formatter.date(from: original)
    }
}

extension ArchivedMedia {
    var isSVG: Bool {
        mimeType.split(separator: ";", maxSplits: 1).first?.lowercased() == "image/svg+xml"
    }
}
