// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import ImageIO

public enum ImportArguments {
    /// Only expand an explicit list. Prose containing links is not a batch request.
    public static func linkList(_ input: String) -> [String]? {
        guard input.utf8.count <= 1_048_576, input.contains("://") else { return nil }
        let tokens = input.split(whereSeparator: \.isWhitespace)
        guard tokens.count > 1 else { return nil }
        var seen = Set<String>(), links = [String]()
        for token in tokens {
            let raw = String(token)
            guard raw.utf8.count < 16384, let url = URL(string: raw),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
            if seen.insert(url.absoluteString).inserted { links.append(url.absoluteString) }
        }
        return links
    }

    /// A queued paste may be retried after a lock, cancellation or app restart.
    public static func queuedID(_ parent: UUID, offset: Int) -> UUID {
        precondition(offset >= 0 && offset <= 1_048_576)
        var bytes = parent.uuid
        bytes.13 ^= UInt8(truncatingIfNeeded: offset >> 16)
        bytes.14 ^= UInt8(truncatingIfNeeded: offset >> 8)
        bytes.15 ^= UInt8(truncatingIfNeeded: offset)
        return UUID(uuid: bytes)
    }

    public static func screenshot(_ request: URL, clipboard: String?) throws -> (page: URL, image: PinAttachment) {
        let invalid = CocoaError(.fileReadCorruptFile)
        let prefix = "data:image/png;base64,"
        guard request.scheme == "mypins", request.host == "screenshot", request.user == nil,
              request.password == nil, request.port == nil, request.path.isEmpty, request.fragment == nil,
              request.absoluteString.utf8.count < 32_000,
              let items = URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 2, let raw = items.first(where: { $0.name == "url" })?.value,
              let page = try webBatch([raw], digest: nil, clipboard: nil).first,
              let digest = items.first(where: { $0.name == "imageDigest" })?.value, digest.utf8.count == 64,
              let text = clipboard, text.utf8.count <= 33_554_432, text.hasPrefix(prefix),
              VaultCrypto.sha256Hex(Data(text.utf8)) == digest,
              let data = Data(base64Encoded: String(text.dropFirst(prefix.count))),
              data.starts(with: [137,80,78,71,13,10,26,10]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...32_000).contains(w), (1...32_000).contains(h), w * h <= 32_000_000,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 400
              ] as CFDictionary) != nil else { throw invalid }
        return (page, PinAttachment(data: data, mimeType: "image/png", filename: "Screenshot.png"))
    }

    public static func webBatch(_ values: [String], digest: String?, clipboard: String?) throws -> [URL] {
        let invalid = CocoaError(.fileReadCorruptFile)
        let inputs: [String]
        if let digest {
            guard values.count == 1, digest.count == 64, let text = clipboard, text.utf8.count <= 1_048_576,
                  VaultCrypto.sha256Hex(Data(text.utf8)) == digest else { throw invalid }
            inputs = try JSONDecoder().decode([String].self, from: Data(text.utf8))
            guard inputs.first == values.first else { throw invalid }
        } else { inputs = values }
        guard (1...180).contains(inputs.count) else { throw invalid }
        return try inputs.map { raw in
            guard raw.utf8.count < 16384, let url = URL(string: raw), url.host?.isEmpty == false,
                  ["http","https"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil
                else { throw invalid }
            return url
        }
    }

    public static func resolve(_ arguments: [String]) throws -> [URL] {
        let invalid = CocoaError(.fileReadInvalidFileName)
        if arguments.first == "--open", arguments.count == 2 {
            let value = arguments[1]
            let prefix = "mypins://item/"
            guard let id = UUID(uuidString: value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value),
                  let link = URL(string: prefix + id.uuidString) else { throw invalid }
            return [link]
        }
        guard arguments.first == "--add", arguments.count > 1 else { throw invalid }
        var files = [URL]()
        var links = [URLQueryItem]()
        for input in arguments.dropFirst() {
            guard !input.isEmpty else { throw invalid }
            if let url = URL(string: input), let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme) {
                guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                      url.absoluteString.utf8.count < 16384 else { throw invalid }
                links.append(URLQueryItem(name: "url", value: url.absoluteString))
            } else {
                let paths = FileManager.default.fileExists(atPath: input) ? [input] : input.components(separatedBy: ",")
                for path in paths {
                    guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { throw invalid }
                    files.append(URL(fileURLWithPath: path).standardizedFileURL)
                }
            }
        }
        if links.isEmpty { return files }
        guard files.isEmpty, links.count <= 180 else { throw invalid }
        var capture = URLComponents()
        capture.scheme = "mypins"
        capture.host = "capture"
        capture.queryItems = links
        guard let url = capture.url, url.absoluteString.utf8.count < 32000 else { throw invalid }
        return [url]
    }
}
