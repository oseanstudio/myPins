// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

// Static, single-period DASH. Plan all requests before fetching any media.
// Reject protected presentations, live manifests and external XML references.
final class DASHManifest: NSObject, XMLParserDelegate {
    struct Track: Sendable {
        let audio: Bool
        let language: String?
        let main: Bool
        let rate: Int
        let seconds: Double
        let parts: [URL]
    }
    private final class Node {
        let name: String
        let attributes: [String:String]
        var text = ""
        var children = [Node]()
        init(_ name: String, _ attributes: [String:String] = [:]) {
            self.name = name
            self.attributes = attributes
        }
        func child(_ name: String) -> Node? { children.first { $0.name == name } }
    }
    private var stack = [Node("root")]
    private var count = 0
    static func matches(_ response: HTTPResponseData) -> Bool {
        response.finalURL.pathExtension.lowercased() == "mpd" ||
        response.mimeType?.lowercased().hasPrefix("application/dash+xml") == true
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        count += 1
        guard count <= 4096, stack.count < 16, name != "ContentProtection",
              name != "SegmentList", !attributes.keys.contains(where: { $0.hasSuffix(":href") })
        else { parser.abortParsing(); return }
        let node = Node(name, attributes)
        stack.last?.children.append(node)
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) {
        if stack.last?.name == "BaseURL" { stack.last?.text += text }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if stack.count > 1 { stack.removeLast() }
    }

    private static func seconds(_ input: String?) -> Double? {
        guard let input, input.hasPrefix("PT") else { return nil }
        var total = 0.0, digits = ""
        for ch in input.dropFirst(2) {
            if ch.isNumber || ch == "." { digits.append(ch); continue }
            guard let value = Double(digits), let scale = ["H":3600.0,"M":60.0,"S":1.0][String(ch)] else { return nil }
            total += value * scale
            digits = ""
        }
        return digits.isEmpty && total > 0 && total <= 14400 ? total : nil
    }

    static func tracks(_ root: HTTPResponseData) throws -> [Track] {
        let data = root.data
        guard data.count <= 1_048_576, !data.contains(0), let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw StreamError.invalid }
        let parser = XMLParser(data: data)
        let delegate = DASHManifest()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), delegate.stack.count == 1, let mpd = delegate.stack.first?.child("MPD"),
              (mpd.attributes["type"] ?? "static") == "static",
              mpd.children.filter({ $0.name == "Period" }).count == 1, let period = mpd.child("Period"),
              let duration = seconds(period.attributes["duration"] ?? mpd.attributes["mediaPresentationDuration"])
        else { throw StreamError.unsupported }
        var tracks = [Track]()
        var total = 0
        for group in period.children where group.name == "AdaptationSet" {
            for rep in group.children where rep.name == "Representation" {
                let mime = rep.attributes["mimeType"] ?? group.attributes["mimeType"]
                guard mime == "video/mp4" || mime == "audio/mp4" else { continue }
                let nodes = [mpd, period, group, rep]
                var base = root.finalURL
                for node in nodes {
                    if let path = node.child("BaseURL")?.text.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                        base = try StreamCapture.resolve(path, from: base)
                    }
                }
                let templates = nodes.compactMap { $0.child("SegmentTemplate") }
                let parts: [URL]
                if templates.isEmpty {
                    guard rep.child("BaseURL") != nil, base != root.finalURL else { throw StreamError.invalid }
                    parts = [base]
                } else {
                    parts = try expand(templates, rep: rep, base: base, duration: duration)
                }
                total += parts.count
                guard total <= 12000, tracks.count < 48 else { throw StreamError.tooLarge }
                tracks.append(Track(audio: mime == "audio/mp4", language: group.attributes["lang"],
                                    main: group.child("Role")?.attributes["value"] == "main",
                                    rate: max(0, Int(rep.attributes["bandwidth"] ?? "") ?? 0),
                                    seconds: duration, parts: parts))
            }
        }
        guard tracks.contains(where: { !$0.audio }) else { throw StreamError.unsupported }
        return tracks
    }

    static func preferredAudio(_ tracks: [Track], languages: [String]) -> Track? {
        let audio = tracks.filter(\.audio).sorted { $0.rate > $1.rate }
        for tag in languages {
            let language = tag.lowercased().split(separator: "-").first
            let choices = audio.filter { $0.language?.lowercased().split(separator: "-").first == language }
            if let match = choices.first(where: \.main) ?? choices.first { return match }
        }
        return audio.first(where: \.main) ?? audio.first
    }

    private static func expand(_ templates: [Node], rep: Node, base: URL, duration: Double) throws -> [URL] {
        var attrs = [String:String]()
        for node in templates { attrs.merge(node.attributes) { _, new in new } }
        guard let initPath = attrs["initialization"], let path = attrs["media"],
              let start = Int(attrs["startNumber"] ?? "1"), (0...Int.max-4096).contains(start),
              let scale = Int(attrs["timescale"] ?? "1"), (1...1_000_000_000).contains(scale)
        else { throw StreamError.invalid }
        func url(_ template: String, index: Int, time: Int) throws -> URL {
            var value = template
            guard value.utf8.count <= 2048, base.absoluteString.utf8.count <= 4096 else { throw StreamError.invalid }
            for (key, replacement) in [("RepresentationID",rep.attributes["id"]),("Bandwidth",rep.attributes["bandwidth"]),
                                       ("Number",String(start+index)),("Time",String(time))] {
                if let replacement {
                    guard replacement.utf8.count < 256 else { throw StreamError.invalid }
                    value = value.replacingOccurrences(of: "$"+key+"$", with: replacement)
                    guard value.utf8.count <= 4096 else { throw StreamError.invalid }
                }
            }
            if value.contains("$Number%0") {
                for width in 1...9 {
                    value = value.replacingOccurrences(of: "$Number%0\(width)d$", with: String(format: "%0*lld", Int32(width), Int64(start+index)))
                }
            }
            guard !value.contains("$"), value.utf8.count <= 4096 else { throw StreamError.unsupported }
            return try StreamCapture.resolve(value, from: base)
        }
        var parts = [try url(initPath, index: 0, time: 0)]
        var time = 0
        func append(_ length: Int, count: Int) throws {
            guard length > 0, count > 0, count <= 2049 - parts.count else { throw StreamError.invalid }
            for _ in 0..<count {
                guard time <= Int.max - length else { throw StreamError.invalid }
                parts.append(try url(path, index: parts.count-1, time: time))
                time += length
            }
        }
        if let timeline = templates.reversed().compactMap({ $0.child("SegmentTimeline") }).first {
            for segment in timeline.children where segment.name == "S" {
                guard let length = Int(segment.attributes["d"] ?? ""), let repeats = Int(segment.attributes["r"] ?? "0"),
                      (0..<2048).contains(repeats) else { throw StreamError.unsupported }
                if let raw = segment.attributes["t"] {
                    guard let offset = Int(raw), offset >= time else { throw StreamError.invalid }
                    time = offset
                }
                try append(length, count: repeats+1)
            }
        } else {
            guard let length = Int(attrs["duration"] ?? ""), length > 0 else { throw StreamError.invalid }
            try append(length, count: Int(ceil(duration * Double(scale) / Double(length))))
        }
        guard parts.count > 1, Set(parts).count == parts.count else { throw StreamError.invalid }
        return parts
    }
}

extension StreamCapture {
    func dashMovie(_ root: HTTPResponseData) async throws -> Data {
        let tracks = try DASHManifest.tracks(root).sorted { $0.rate > $1.rate }
        func download(_ track: DASHManifest.Track, maximum: Int) async throws -> Data {
            var data = Data()
            for part in track.parts {
                try Task.checkCancellation()
                guard data.count < maximum else { throw StreamError.tooLarge }
                let bytes = try await fetch(part, maximum: maximum - data.count).data
                guard bytes.count >= 8 else { throw StreamError.invalid }
                if data.isEmpty {
                    guard bytes.dropFirst(4).starts(with: "ftyp".utf8) else { throw StreamError.invalid }
                } else if !["moof","styp","sidx","emsg","prft","free"].contains(String(decoding: bytes[4..<8], as: UTF8.self)) {
                    throw StreamError.invalid
                }
                data.append(bytes)
            }
            return data
        }
        let audio = DASHManifest.preferredAudio(tracks, languages: Locale.preferredLanguages)
        let video = tracks.filter { !$0.audio }
        guard let selected = video.first(where: {
            (Double($0.rate) + Double(audio?.rate ?? 0)) * $0.seconds / 8 <= Double(limit)
        }) ?? video.last else { throw StreamError.invalid }
        let picture = try await download(selected, maximum: limit)
        var sound: Data?
        if let audio { sound = try await download(audio, maximum: limit-picture.count) }
        return try await StreamMovie.assemble(picture, audio: sound, limit: limit)
    }
}
