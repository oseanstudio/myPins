// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

final class StreamRedirects: NSObject, URLSessionDownloadDelegate {
    let maximum: Int64
    init(maximum: Int) { self.maximum = Int64(maximum) }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > maximum || totalBytesExpectedToWrite > maximum { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let from = response.url, let to = request.url,
              (try? StreamCapture.resolve(to.absoluteString, from: from)) != nil else { completionHandler(nil); return }
        completionHandler(request)
    }
}

enum StreamError: Error { case invalid, unsupported, tooLarge }

/// Download only complete, clear HLS presentations. No playback keys or live polling.
struct StreamCapture: Sendable {
    let http: HTTPClient
    let limit: Int

    static func isPlaylist(_ response: HTTPResponseData) -> Bool {
        DASHManifest.matches(response) || response.data.starts(with: "#EXTM3U".utf8) || response.finalURL.pathExtension.lowercased() == "m3u8" ||
            response.mimeType?.lowercased().contains("mpegurl") == true
    }

    static func resolve(_ value: String, from base: URL) throws -> URL {
        guard let url = URL(string: value, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "https" || (scheme == "http" && base.scheme == "http"),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              !host.contains(":"), !host.hasSuffix(".local"), host != "localhost",
              host.contains("."), !host.allSatisfy({ $0.isNumber || $0 == "." })
        else { throw StreamError.invalid }
        return url
    }

    private static func attributes(_ line: String) -> [String:String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var input = line[line.index(after: colon)...]
        var result: [String:String] = [:]
        while let equal = input.firstIndex(of: "=") {
            let key = input[..<equal].trimmingCharacters(in: .whitespaces)
            input = input[input.index(after: equal)...]
            if input.first == "\"" {
                input = input.dropFirst()
                guard let end = input.firstIndex(of: "\"") else { break }
                result[key] = String(input[..<end])
                input = input[input.index(after: end)...]
            } else {
                let value = input.prefix { $0 != "," }
                result[key] = String(value)
                input = input.dropFirst(value.count)
            }
            guard input.first == "," else { break }
            input = input.dropFirst()
        }
        return result
    }

    private static func lines(_ response: HTTPResponseData) throws -> [String] {
        guard response.data.count <= 1_048_576,
              let text = String(data: response.data, encoding: .utf8) else { throw StreamError.invalid }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.first == "#EXTM3U", lines.count <= 12000, lines.allSatisfy({ $0.utf8.count < 16384 }) else { throw StreamError.invalid }
        for line in lines {
            if line.hasPrefix("#EXT-X-SESSION-KEY:") || line.hasPrefix("#EXT-X-KEY:") && attributes(line)["METHOD"] != "NONE" {
                throw StreamError.unsupported
            }
        }
        return lines
    }

    func fetch(_ url: URL, range: Range<Int>? = nil, maximum: Int) async throws -> HTTPResponseData {
        try Task.checkCancellation()
        guard maximum > 0, (range?.count ?? 0) <= maximum else { throw StreamError.tooLarge }
        var headers = ["Accept-Encoding":"identity"]
        if let range { headers["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound - 1)" }
        let data: HTTPResponseData
        if let network = http as? URLSessionHTTPClient {
            data = try await network.streamPart(url, headers: headers, maximum: maximum)
        } else { data = try await http.get(url, headers: headers) }
        _ = try Self.resolve(data.finalURL.absoluteString, from: url)
        guard data.statusCode == (range == nil ? 200 : 206), !data.data.isEmpty, data.data.count <= maximum,
              range == nil || data.data.count == range?.count else { throw StreamError.invalid }
        return data
    }

    private struct Part {
        let url: URL
        let range: Range<Int>?
        init(url: URL, spec: String?, previous: Part?) throws {
            self.url = url
            guard let spec else { range = nil; return }
            let pieces = spec.split(separator: "@", omittingEmptySubsequences: false)
            guard (1...2).contains(pieces.count), let length = Int(pieces[0]), length > 0,
                  let start = pieces.count == 2 ? Int(pieces[1]) : (previous?.url == url ? previous?.range?.upperBound : nil),
                  start >= 0, start <= Int.max - length else { throw StreamError.invalid }
            range = start..<(start + length)
        }
    }

    private func rendition(_ playlist: HTTPResponseData, maximum: Int) async throws -> Data {
        let lines = try Self.lines(playlist)
        guard lines.contains("#EXT-X-ENDLIST"), !lines.contains("#EXT-X-DISCONTINUITY"), !lines.contains("#EXT-X-GAP") else {
            throw StreamError.unsupported
        }
        var parts: [Part] = []
        var spec: String?
        var initialization: Part?
        var duration = 0.0
        for line in lines {
            if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = Self.attributes(line)
                guard initialization == nil, parts.isEmpty, let path = attrs["URI"] else { throw StreamError.unsupported }
                initialization = try Part(url: Self.resolve(path, from: playlist.finalURL), spec: attrs["BYTERANGE"], previous: nil)
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                spec = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
            } else if line.hasPrefix("#EXTINF:") {
                guard let raw = line.dropFirst(8).split(separator: ",").first, let time = Double(raw), time.isFinite, time > 0 else {
                    throw StreamError.invalid
                }
                duration += time
            } else if !line.hasPrefix("#") {
                guard parts.count < 2048 else { throw StreamError.tooLarge }
                let url = try Self.resolve(line, from: playlist.finalURL)
                parts.append(try Part(url: url, spec: spec, previous: parts.last))
                spec = nil
            }
        }
        guard !parts.isEmpty, duration > 0, duration <= 14400 else { throw StreamError.invalid }
        var bytes = Data()
        var mux: TransportMux?
        var remaining = maximum
        if let initialization {
            bytes = try await fetch(initialization.url, range: initialization.range, maximum: remaining).data
            guard bytes.dropFirst(4).starts(with: "ftyp".utf8) else { throw StreamError.invalid }
            remaining -= bytes.count
        }
        for part in parts {
            let data = try await fetch(part.url, range: part.range, maximum: remaining).data
            remaining -= data.count
            if initialization != nil {
                guard data.count >= 8, ["styp","moof","sidx","emsg","prft","free"].contains(String(decoding: data[4..<8], as: UTF8.self))
                    else { throw StreamError.invalid }
                bytes.append(data)
            } else {
                if mux == nil { mux = try TransportMux(limit: maximum) }
                try mux?.push(data)
            }
        }
        if let mux { return try mux.finish() }
        return bytes
    }

    func movie(_ root: HTTPResponseData) async throws -> Data {
        if DASHManifest.matches(root) { return try await dashMovie(root) }
        let lines = try Self.lines(root)
        var variants: [(rate: Int, path: String, group: String?)] = []
        var audio: [String:String] = [:]
        for (i, line) in lines.enumerated() {
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attrs = Self.attributes(line)
                if attrs["TYPE"] == "AUDIO", let group = attrs["GROUP-ID"], let path = attrs["URI"],
                   attrs["DEFAULT"] == "YES" || audio[group] == nil { audio[group] = path }
            }
            if line.hasPrefix("#EXT-X-STREAM-INF:"), i + 1 < lines.count, !lines[i+1].hasPrefix("#") {
                let attrs = Self.attributes(line)
                variants.append((Int(attrs["BANDWIDTH"] ?? "") ?? 0, lines[i+1], attrs["AUDIO"]))
            }
        }
        if variants.isEmpty {
            let data = try await rendition(root, maximum: limit)
            return try await StreamMovie.assemble(data, audio: nil, limit: limit)
        }
        for variant in variants.sorted(by: { $0.rate > $1.rate }).prefix(5) {
            do {
                let url = try Self.resolve(variant.path, from: root.finalURL)
                let list = try await fetch(url, maximum: 1_048_576)
                let time = try Self.lines(list).reduce(0.0) { value, line in
                    guard line.hasPrefix("#EXTINF:"), let first = line.dropFirst(8).split(separator: ",").first else { return value }
                    return value + (Double(first) ?? 0)
                }
                if time * Double(variant.rate) / 8 > Double(limit) * 1.25, variant.rate > (variants.map(\.rate).min() ?? 0) { continue }
                let video = try await rendition(list, maximum: limit)
                var sound: Data?
                if let group = variant.group, let path = audio[group] {
                    let audioURL = try Self.resolve(path, from: root.finalURL)
                    let soundList = try await fetch(audioURL, maximum: 1_048_576)
                    sound = try await rendition(soundList, maximum: limit - video.count)
                }
                return try await StreamMovie.assemble(video, audio: sound, limit: limit)
            } catch { try Task.checkCancellation() }
        }
        throw StreamError.unsupported
    }
}