// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import UniformTypeIdentifiers
import ImageIO

/// Inspect a bounded prefix. Do not rename, rewrite or re-encrypt existing files.
public enum PreviewContent {
    public static func type(_ bytes: Data) -> UTType? {
        let prefix = Data(bytes.prefix(65536))
        if prefix.starts(with: "%PDF-".utf8) { return .pdf }
        if let source = CGImageSourceCreateWithData(prefix as CFData, nil),
           let id = CGImageSourceGetType(source), let kind = UTType(id as String), kind.conforms(to: .image) {
            return kind
        }
        if prefix.count >= 12, prefix[4..<8].elementsEqual("ftyp".utf8) {
            let brand = String(decoding: prefix[8..<12], as: UTF8.self)
            switch brand {
            case "qt  ": return .quickTimeMovie
            case "isom", "mp41", "mp42", "avc1", "M4V ", "iso2", "iso5", "iso6": return .mpeg4Movie
            case "M4A ": return .mpeg4Audio
            default: return nil
            }
        }
        return nil
    }

    public static func excerpt(_ data: Data) -> String? {
        let prefix = data.prefix(4096)
        if data.count < 65536, data.starts(with: "bplist".utf8) || data.starts(with: "<?xml".utf8),
           let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            let candidates = [list["URL"] as? String, list["NS.relative"] as? String].compactMap { $0 }
                + ((list["$objects"] as? [Any]) ?? []).compactMap { $0 as? String }
            return candidates.first { value in
                guard let parsed = URL(string: value), let scheme = parsed.scheme, parsed.host != nil else { return false }
                return ["http", "https"].contains(scheme)
            }
        }
        guard !prefix.isEmpty else { return nil }
        let raw = String(decoding: prefix, as: UTF8.self)
        guard !raw.dropLast().contains("\u{fffd}"),
              !raw.unicodeScalars.contains(where: { $0.value < 32 && !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(400))
    }

    public static func title(_ pin: Clip) -> String {
        let file = pin.media.first
        let options = [pin.title, pin.postText, file?.altText, file?.filename, pin.siteName]
        for case let value? in options {
            let label = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, !["data","data.dat","data.bin","public.data","attachment","application/octet-stream"].contains(label.lowercased()) else { continue }
            return String(label.prefix(200))
        }
        guard let file else { return AppLanguage.text("Note") }
        return AppLanguage.text(file.kind == .image ? "Image" : file.kind == .video ? "Video" : file.kind == .audio ? "Audio" : "Document")
    }

    public static func recovered(_ file: ArchivedMedia, from data: Data) -> ArchivedMedia {
        guard file.kind == .document, let type = type(data), let ext = type.preferredFilenameExtension else { return file }
        var result = file
        if type.conforms(to: .image) { result.kind = .image }
        if type.conforms(to: .movie) { result.kind = .video }
        if type.conforms(to: .audio) { result.kind = .audio }
        result.mimeType = type.preferredMIMEType ?? file.mimeType
        if ((file.filename ?? "") as NSString).pathExtension.lowercased() != ext {
            result.filename = "Preview." + ext
        }
        return result
    }

    static func iconURL(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), !host.hasSuffix(".local"), host != "clipboard.local",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let tld = host.split(separator: ".").last, tld.count >= 2, tld.allSatisfy(\.isLetter),
              !["internal", "lan", "home", "localhost", "test", "invalid"].contains(tld) else { return nil }
        return try? StreamCapture.resolve("https://" + host + "/favicon.ico", from: url)
    }
}

#if os(iOS)
import SwiftUI

private final class NoIconRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private actor SiteIcons {
    static let shared = SiteIcons()
    private var tasks = [URL: Task<CGImage?, Never>]()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 6
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoIconRedirects(), delegateQueue: nil)
    }()

    func icon(_ address: URL) async -> CGImage? {
        guard let url = PreviewContent.iconURL(address) else { return nil }
        if let task = tasks[url] { return await task.value }
        if tasks.count >= 128, let key = tasks.keys.first { tasks.removeValue(forKey: key) }
        let task = Task.detached(priority: .utility) { [session] () -> CGImage? in
            do {
                let (bytes, response) = try await session.bytes(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= 262144 else { return nil }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 262144 else { return nil }
                    data.append(byte)
                }
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 48
                ] as CFDictionary)
            } catch { return nil }
        }
        tasks[url] = task
        return await task.value
    }
}

/// Only the HTTPS origin receives the icon request, never the saved path or query.
public struct PinSourceLine: View {
    let url: URL
    public init(url: URL) { self.url = url }
    @State private var icon: CGImage?
    @AppStorage("showSiteIcons") private var enabled = true
    private var label: String {
        let host = url.host ?? ""
        let path = url.path == "/" ? "" : url.path
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + path
    }
    public var body: some View {
        HStack(spacing: 5) {
            Group {
                if let icon { Image(decorative: icon, scale: 2).resizable().scaledToFit() }
                else {
                    Text(String((url.host ?? "").replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
                }
            }.frame(width: 15, height: 15).clipShape(.rect(cornerRadius: 4))
            Text(verbatim: label).font(.caption2.weight(.medium)).lineLimit(1)
                .truncationMode(.tail).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
        .task(id: enabled ? url.host : nil) {
            icon = nil
            guard enabled else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let result = await SiteIcons.shared.icon(url)
            if !Task.isCancelled { icon = result }
        }
    }
}

public extension Clip {
    var previewAddress: URL? { WebSnapshot.link(self) }
}
#endif
