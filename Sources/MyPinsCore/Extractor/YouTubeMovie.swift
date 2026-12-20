// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// Only public, directly linked, combined MP4s. Never store a temporary CDN URL.
enum YouTubeMovie {
    static func watchURL(_ input: URL) -> URL? {
        guard CaptureService.match(input) == .youtube,
              let host = input.host?.lowercased(), input.user == nil, input.password == nil,
              ["http","https"].contains(input.scheme ?? "") else { return nil }
        let parts = input.path.split(separator: "/")
        let id: String?
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            id = parts.first.map(String.init)
        } else if parts.first == "watch" {
            id = URLComponents(url: input, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        } else if parts.count >= 2, ["embed","shorts","live"].contains(String(parts[0])) {
            id = String(parts[1])
        } else { return nil }
        guard let id, id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=" + id)
    }

    static func allowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host.hasSuffix(".googlevideo.com"),
              url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return url.path == "/videoplayback"
    }

    static func choices(_ page: Data, watch: URL, height: Int, limit: Int) -> [URL] {
        guard page.count <= 8 * 1024 * 1024, height > 0,
              let marker = page.range(of: Data("ytInitialPlayerResponse = ".utf8)) else { return [] }
        let rest = page[marker.upperBound...]
        guard rest.first == 123 else { return [] }
        var quoted = false, escape = false, depth = 0
        var end: Int?
        for i in rest.indices {
            let byte = rest[i]
            if escape { escape = false; continue }
            if quoted && byte == 92 { escape = true; continue }
            if byte == 34 { quoted.toggle(); continue }
            if quoted { continue }
            if byte == 123 { depth += 1 }
            if byte == 125 { depth -= 1 }
            if depth == 0 { end = i; break }
        }
        guard let end, let json = try? JSONSerialization.jsonObject(with: Data(rest[...end])) as? [String:Any],
              let state = json["playabilityStatus"] as? [String:Any], state["status"] as? String == "OK",
              let details = json["videoDetails"] as? [String:Any], details["videoId"] as? String == String(watch.absoluteString.suffix(11)),
              details["isLive"] as? Bool != true,
              let streams = json["streamingData"] as? [String:Any], streams["licenseInfos"] == nil,
              let formats = streams["formats"] as? [[String:Any]] else { return [] }
        var found: [(Int, URL)] = []
        for entry in formats {
            guard let size = entry["height"] as? Int, (1...height).contains(size),
                  let mime = entry["mimeType"] as? String, mime.hasPrefix("video/mp4"), mime.contains("mp4a"),
                  entry["drmFamilies"] == nil, entry["signatureCipher"] == nil, entry["cipher"] == nil,
                  let path = entry["url"] as? String, let url = URL(string: path), allowed(url) else { continue }
            if let length = entry["contentLength"] as? String, let n = Int(length), n > limit { continue }
            found.append((size, url))
        }
        return found.sorted { $0.0 > $1.0 }.map(\.1)
    }

    static func download(_ input: String, height: Int, limit: Int, http: HTTPClient) async -> Data? {
        guard height > 0, let input = URL(string: input), let watch = watchURL(input),
              let page = try? await fetch(watch, http, 8 * 1024 * 1024), page.statusCode == 200 else { return nil }
        for url in choices(page.data, watch: watch, height: height, limit: limit).prefix(3) {
            guard !Task.isCancelled else { return nil }
            guard let response = try? await fetch(url, http, limit), allowed(response.finalURL),
                  response.statusCode == 200, response.data.count <= limit,
                  PreviewContent.type(response.data) == .mpeg4Movie else { continue }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try response.data.write(to: file, options: .atomic)
                let asset = AVURLAsset(url: file)
                guard try await asset.load(.isPlayable), try await !asset.load(.hasProtectedContent),
                      try await !asset.loadTracks(withMediaType: .video).isEmpty,
                      try await !asset.loadTracks(withMediaType: .audio).isEmpty else { continue }
                return response.data
            } catch { continue }
        }
        return nil
    }

    private static func fetch(_ url: URL, _ client: HTTPClient, _ maximum: Int) async throws -> HTTPResponseData {
        if let network = client as? URLSessionHTTPClient {
            return try await network.streamPart(url, headers: [:], maximum: maximum)
        }
        return try await client.get(url, headers: [:])
    }
}
