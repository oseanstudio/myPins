// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public struct VisualInfo: Codable, Hashable, Sendable {
    public var text: String
    public var labels: [String]
    public var colors: [String]
    public var coverage: [Double]?
    public var capturedAt: Date?
    var imageSignature: Data?

    func colorScore(_ target: Int) -> Double {
        var score = 0.0
        for (index, hex) in colors.enumerated() {
            guard let color = Int(hex, radix: 16) else { continue }
            var squared = 0
            for shift in [0, 8, 16] {
                let delta = ((target >> shift) & 255) - ((color >> shift) & 255)
                squared += delta * delta
            }
            guard squared < 6400 else { continue }
            // Older palettes have only the dominant-first order.
            var weight = 1 / Double(index + 1)
            if let coverage, coverage.indices.contains(index), coverage[index] > 0 {
                weight = min(1, coverage[index])
            }
            score += weight * (1 - Double(squared) / 6400)
        }
        return score
    }
    public var width: Int
    public var height: Int
}

extension Clip {
    var creationDate: Date { visual?.capturedAt ?? media.first?.createdAt ?? publishedAt ?? savedAt }
    var playbackDuration: Double? { media.compactMap(\.durationSeconds).filter { $0.isFinite && $0 >= 0 }.max() }
    var bytes: Int { media.reduce(0) { $0 + $1.byteSize } }
    var paths: [String] { [folder].compactMap { $0 } + (additionalFolders ?? []) }
    /// Single-line data for tools. Keep private annotations and local placeholder URLs out of the clipboard.
    public static func agentReferences(_ pins: [Clip]) -> String {
        let records = pins.filter { $0.trashedAt == nil }.map { pin in
            var record = ["item": "mypins://item/" + pin.id.uuidString, "id": pin.id.uuidString,
                          "title": String(pin.title.prefix(256))]
            if let url = URL(string: pin.url), let host = url.host, !host.isEmpty,
               host.lowercased() != "clipboard.local", url.user == nil, url.password == nil,
               ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                record["url"] = pin.url
            }
            return record
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    public var reference: String {
        ([displayTitle, url] + (sourceLinks ?? []) + [uploaderDisplayName, uploaderHandle, context, notes, tags.joined(separator: ", ")].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

enum PinSource: String, CaseIterable, Sendable {
    case x = "X", instagram = "Instagram", pinterest = "Pinterest", youtube = "YouTube", bluesky = "Bluesky", threads = "Threads", tiktok = "TikTok"
    var query: String { "source:" + rawValue.lowercased() }

    static func identify(_ clip: Clip) -> Self? {
        for address in [clip.url] + (clip.sourceLinks ?? []) {
            guard let host = URL(string: address)?.host?.lowercased() else { continue }
            let domain = host.split(separator: ".").suffix(2).joined(separator: ".")
            switch domain {
            case "x.com", "twitter.com", "vxtwitter.com", "fxtwitter.com", "twimg.com": return .x
            case "instagram.com", "cdninstagram.com": return .instagram
            case "pinterest.com", "pin.it", "pinimg.com": return .pinterest
            case "youtube.com", "youtu.be": return .youtube
            case "bsky.app", "bsky.social": return .bluesky
            case "threads.net", "threads.com": return .threads
            case "tiktok.com": return .tiktok
            default: continue
            }
        }
        return nil
    }
}

struct SidebarCounts: Equatable, Sendable {
    var filters = [ClipFilter:Int]()
    var paths = [String:Int]()
    var sources = [PinSource:Int]()
    var tags = [String:Int]()
    var tagNames = [String:String]()
    private(set) var quickTags = [String]()

    init() {}
    init(_ pins: some Sequence<Clip>) {
        for pin in pins {
            if pin.trashedAt != nil { filters[.trash, default: 0] += 1; continue }
            if pin.isArchived { filters[.archived, default: 0] += 1; continue }
            filters[.all, default: 0] += 1
            if pin.url == Clip.clipboardTextURL { filters[.notes, default: 0] += 1 }
            if pin.url == Clip.clipboardFileURL, pin.visual?.labels == ["color"] { filters[.colors, default: 0] += 1 }
            let url = pin.url.lowercased()
            if (url.hasPrefix("https://") || url.hasPrefix("http://")) && !url.hasPrefix("https://clipboard.local/") {
                filters[.links, default: 0] += 1
            }
            if pin.isFavorite { filters[.favorites, default: 0] += 1 }
            if pin.paths.isEmpty { filters[.inbox, default: 0] += 1 }
            if !pin.media.isEmpty { filters[.withMedia, default: 0] += 1 }
            if let source = PinSource.identify(pin) { sources[source, default: 0] += 1 }
            var counted = Set<String>()
            for name in pin.tags {
                let key = name.lowercased()
                if let label = tagNames[key] { tagNames[key] = min(label, name) }
                else { tagNames[key] = name }
                if counted.insert(key).inserted { tags[key, default: 0] += 1 }
            }
            var seen = Set<String>()
            for path in pin.paths {
                var prefix = ""
                for part in path.split(separator: "/") {
                    prefix += (prefix.isEmpty ? "" : "/") + part
                    if seen.insert(prefix).inserted { paths[prefix, default: 0] += 1 }
                }
            }
        }
        quickTags = tags.keys.sorted { left, right in
            let a = tags[left, default: 0], b = tags[right, default: 0]
            return a == b ? left < right : a > b
        }.prefix(6).compactMap { tagNames[$0] }
    }
}

public enum LibraryFilterPreset: String, CaseIterable, Identifiable, Sendable {
    case image, video, gif, square, favorite, link, note, pdf, audio, document

    public var id: Self { self }
    public static let common: [Self] = [.image, .video, .gif, .square, .favorite]

    public var title: String {
        switch self {
        case .gif: AppLanguage.text("GIF")
        case .pdf: AppLanguage.text("PDF")
        case .square: AppLanguage.text("Square")
        case .favorite: AppLanguage.text("Favorites")
        default: AppLanguage.text(rawValue.capitalized)
        }
    }

    private var token: String {
        switch self {
        case .square: "shape:square"
        case .favorite: "is:favorite"
        default: "type:" + rawValue
        }
    }

    public func isApplied(to query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).contains { matches($0) }
    }

    public func toggled(in query: String) -> String {
        let active = isApplied(to: query)
        let words = query.split(whereSeparator: \.isWhitespace).filter { word in
            if active || self == .favorite { return !matches(word) }
            let parts = word.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return true }
            return parts[0].lowercased() != (self == .square ? "shape" : "type")
        }
        return ((active ? [] : [token]) + words.map(String.init)).joined(separator: " ")
    }

    private func matches(_ word: Substring) -> Bool {
        let spelling = word.lowercased()
        return (spelling.removingPercentEncoding ?? spelling) == token
    }
}

struct LibraryQuery {
    var text = ""
    var groups = [String:Set<String>]()
    var terms: [(String,String)] = []
    init(_ raw: String) {
        var words = [String]()
        for token in raw.split(whereSeparator: \.isWhitespace) {
            if token.count == 7, token.first == "#", token.dropFirst().allSatisfy(\.isHexDigit) {
                terms.append(("color", String(token.dropFirst())))
                continue
            }
            let parts = token.lowercased().split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, ["source","tag","taggroup","author","by","site","type","color","shape","has","is","before","after","location","stack","larger","smaller","longer","shorter","width","height"].contains(parts[0]) {
                terms.append((parts[0],parts[1].removingPercentEncoding ?? parts[1]))
            } else { words.append(String(token)) }
        }
        text = words.joined(separator: " ")
    }

    func apply(_ source: [Clip], folder: String?, filter: ClipFilter, sort: SortMode, limit: Int) -> [Clip] {
        var scores = [UUID: Double]()
        var items = source.filter { clip in
            guard (clip.trashedAt != nil) == (filter == .trash) else { return false }
            if filter == .inbox && !clip.paths.isEmpty { return false }
            if let folder, !clip.paths.contains(where: { $0 == folder || $0.hasPrefix(folder + "/") }) { return false }
            return terms.allSatisfy { key, value in
                switch key {
                case "taggroup":
                    guard let names = groups[value] else { return false }
                    return clip.tags.contains { names.contains($0.lowercased()) }
                case "tag": return clip.tags.contains { $0.lowercased() == value || $0.lowercased().hasPrefix(value + "/") }
                case "location":
                    return clip.paths.contains { $0.localizedCaseInsensitiveContains(value) }
                case "stack":
                    return clip.stackPath?.contains { $0.localizedCaseInsensitiveContains(value) } == true
                case "larger", "smaller", "longer", "shorter", "width", "height":
                    guard let threshold = Double(value), threshold.isFinite, threshold >= 0 else { return false }
                    switch key {
                    case "larger": return Double(clip.bytes) > threshold * 1_000_000
                    case "smaller": return !clip.media.isEmpty && Double(clip.bytes) < threshold * 1_000_000
                    case "width": return clip.visual.map { Double($0.width) >= threshold } ?? false
                    case "height": return clip.visual.map { Double($0.height) >= threshold } ?? false
                    default:
                        guard let duration = clip.playbackDuration else { return false }
                        return key == "longer" ? duration > threshold : duration < threshold
                    }
                case "author", "by":
                    if value.hasPrefix("@") {
                        return clip.uploaderHandle?.caseInsensitiveCompare(value) == .orderedSame
                    }
                    return [clip.uploaderHandle, clip.uploaderDisplayName].contains {
                        $0?.localizedCaseInsensitiveContains(value) == true
                    }
                case "source": return PinSource.identify(clip)?.rawValue.lowercased() == value
                case "site":
                    guard let host = URL(string: clip.url)?.host?.lowercased() else { return false }
                    return host == value || host.hasSuffix("." + value)
                case "type":
                    if value == "note" { return clip.url == Clip.clipboardTextURL }
                    if value == "pdf" { return clip.media.contains(where: \.isPDF) }
                    if value == "link" { return clip.url.hasPrefix("http") && !clip.url.hasPrefix("https://clipboard.local/") }
                    if value == "gif" { return clip.hasGIF }
                    return clip.media.contains { $0.kind.rawValue == value || $0.mimeType.lowercased().hasSuffix("/" + value) }
                case "color":
                    guard let target = Int(value.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16), target <= 0xffffff, target >= 0 else { return false }
                    guard let score = clip.visual?.colorScore(target), score > 0 else { return false }
                    scores[clip.id, default: 0] += score
                    return true
                case "shape":
                    guard let v = clip.visual else { return false }
                    return value == (v.width == v.height ? "square" : v.width > v.height ? "landscape" : "portrait")
                case "has":
                    switch value {
                    case "notes": return !clip.notes.isEmpty
                    case "tags": return !clip.tags.isEmpty
                    case "text": return clip.visual?.text.isEmpty == false
                    default: return false
                    }
                case "is":
                    switch value {
                    case "favorite": return clip.isFavorite
                    case "untagged": return clip.tags.isEmpty
                    case "duplicate": return true
                    default: return false
                    }
                case "before","after":
                    guard let day = try? Date(value, strategy: .iso8601.year().month().day()) else { return false }
                    return key == "before" ? clip.savedAt < day : clip.savedAt >= day
                default: return false
                }
            }
        }
        if terms.contains(where: { $0 == ("is","duplicate") }) {
            var seen = Set<String>(), repeated = Set<String>()
            for clip in items {
                for hash in Set(clip.media.map(\.sha256)) where !hash.isEmpty && !seen.insert(hash).inserted { repeated.insert(hash) }
            }
            items.removeAll { $0.media.allSatisfy { !repeated.contains($0.sha256) } }
        }
        switch sort {
        case .created: items.sort { $0.creationDate > $1.creationDate }
        case .duration: items.sort { ($0.playbackDuration ?? -1) > ($1.playbackDuration ?? -1) }
        case .largest: items.sort { $0.bytes > $1.bytes }
        case .nameAscending, .nameDescending:
            items.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == (sort == .nameAscending ? .orderedAscending : .orderedDescending) }
        case .random: items.shuffle()
        default: break
        }
        if !scores.isEmpty {
            items.sort { scores[$0.id, default: 0] > scores[$1.id, default: 0] }
        }
        return limit < 0 ? items : Array(items.prefix(limit))
    }
}
