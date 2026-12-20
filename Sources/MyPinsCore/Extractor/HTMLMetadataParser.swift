// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public struct ExtractedPageMetadata: Sendable, Equatable {
    public var canonicalURL: String?
    public var title: String
    public var description: String
    public var bodyText: String
    public var uploaderHandle: String?
    public var uploaderDisplayName: String?
    public var siteName: String?
    public var imageURLs: [String]
    public var videoURLs: [String]
    public var publishedAt: Date?

    public init(
        canonicalURL: String? = nil,
        title: String = "",
        description: String = "",
        bodyText: String = "",
        uploaderHandle: String? = nil,
        uploaderDisplayName: String? = nil,
        siteName: String? = nil,
        imageURLs: [String] = [],
        videoURLs: [String] = [],
        publishedAt: Date? = nil
    ) {
        self.canonicalURL = canonicalURL
        self.title = title
        self.description = description
        self.bodyText = bodyText
        self.uploaderHandle = uploaderHandle
        self.uploaderDisplayName = uploaderDisplayName
        self.siteName = siteName
        self.imageURLs = imageURLs
        self.videoURLs = videoURLs
        self.publishedAt = publishedAt
    }
}

/// Zero-dependency HTML metadata, `@handle`, media URL, and readable text extractor.
public enum HTMLMetadataParser {
    public static func parse(html: String, baseURL: URL) -> ExtractedPageMetadata {
        let metaMap = extractMetaTags(from: html)
        let ldJSON = extractJSONLD(from: html)

        let rawTitle = firstNonEmpty([
            metaMap["og:title"],
            metaMap["twitter:title"],
            ldJSON.headline,
            extractTagContent(tag: "title", in: html)
        ]) ?? ""

        let rawDescription = firstNonEmpty([
            metaMap["og:description"],
            metaMap["twitter:description"],
            metaMap["description"],
            ldJSON.description
        ]) ?? ""

        let siteName = firstNonEmpty([
            metaMap["og:site_name"],
            metaMap["application-name"],
            baseURL.host
        ])

        let canonicalURL = extractCanonicalURL(from: html, baseURL: baseURL)

        let inferredHandleFromURL = inferHandleFromURL(baseURL)
        let inferredHandleFromMeta = firstNonEmpty([
            metaMap["twitter:creator"],
            metaMap["fediverse:creator"],
            ldJSON.authorHandle,
            extractAtHandleFromText(rawTitle),
            extractAtHandleFromText(rawDescription)
        ])

        let uploaderHandle = Clip.normalizeHandle(
            firstNonEmpty([inferredHandleFromURL, inferredHandleFromMeta])
        )

        let uploaderDisplayName = firstNonEmpty([
            ldJSON.authorName,
            metaMap["author"],
            metaMap["article:author"],
            extractDisplayNameBeforeHandle(in: rawTitle)
        ])

        var imageCandidates: [String] = []
        let priorityMetaImages = [
            metaMap["og:image:secure_url"],
            metaMap["og:image:url"],
            metaMap["og:image"],
            metaMap["twitter:image:src"],
            metaMap["twitter:image"]
        ].compactMap { $0 }

        for candidate in priorityMetaImages + ldJSON.imageURLs + extractBodyImageURLs(from: html, baseURL: baseURL) {
            if let resolved = resolveURLString(candidate, baseURL: baseURL),
               !isLikelyChromeOrPixel(resolved),
               !imageCandidates.contains(resolved) {
                imageCandidates.append(resolved)
            }
        }

        var videoCandidates: [String] = []
        let priorityMetaVideos = [
            metaMap["og:video:secure_url"],
            metaMap["og:video:url"],
            metaMap["og:video"],
            metaMap["twitter:player:stream"]
        ].compactMap { $0 }
        for candidate in priorityMetaVideos + extractBodyVideoURLs(from: html, baseURL: baseURL) {
            if let resolved = resolveURLString(candidate, baseURL: baseURL),
               !videoCandidates.contains(resolved) {
                videoCandidates.append(resolved)
            }
        }

        let normalized = html.replacingOccurrences(of: #"\/"#, with: "/")
        if let playlist = firstMatch(pattern: #"(?i)["'](https?://[^"' <>\s]{1,2048}\.(?:m3u8|mpd)(?:\?[^"'\s<>]{0,2048})?)["']"#, in: normalized),
           let value = resolveURLString(playlist, baseURL: baseURL), !videoCandidates.contains(value) {
            videoCandidates.append(value)
        }
        if let source = firstMatch(pattern: #"(?i)<iframe\b[^>]*\bsrc\s*=\s*["'](https://(?:[a-z0-9-]+\.)?(?:cloudflarestream\.com|videodelivery\.net)/[a-z0-9_-]+)/iframe"#, in: normalized) {
            let playlist = source + "/manifest/video.m3u8"
            if !videoCandidates.contains(playlist) { videoCandidates.append(playlist) }
        }

        let readableBody = firstNonEmpty([
            ldJSON.articleBody,
            extractReadablePlainText(from: html)
        ]) ?? ""

        let publishedAt = parseISODate(
            firstNonEmpty([
                metaMap["article:published_time"],
                metaMap["og:updated_time"],
                ldJSON.datePublished
            ])
        )

        return ExtractedPageMetadata(
            canonicalURL: canonicalURL,
            title: decodeEntities(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines),
            description: decodeEntities(rawDescription).trimmingCharacters(in: .whitespacesAndNewlines),
            bodyText: readableBody,
            uploaderHandle: uploaderHandle,
            uploaderDisplayName: uploaderDisplayName.map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) },
            siteName: siteName.map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) },
            imageURLs: imageCandidates,
            videoURLs: videoCandidates,
            publishedAt: publishedAt
        )
    }

    public static func inferPlatform(from url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        if host.contains("x.com") || host.contains("twitter.com") || host.contains("fxtwitter.com") || host.contains("vxtwitter.com") {
            return "x.com"
        }
        if host.contains("bsky.app") { return "bsky.app" }
        if host.contains("reddit.com") || host.contains("redd.it") { return "reddit.com" }
        if host.contains("youtube.com") || host.contains("youtu.be") { return "youtube.com" }
        if host.contains("github.com") { return "github.com" }
        if host.contains("instagram.com") { return "instagram.com" }
        if host.contains("threads.net") || host.contains("threads.com") { return "threads.net" }
        if host.contains("tiktok.com") { return "tiktok.com" }
        let segments = url.pathComponents.filter { $0 != "/" }
        if let first = segments.first, first.hasPrefix("@") {
            return host.isEmpty ? "fediverse" : host
        }
        return host.isEmpty ? "web" : host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    public static func inferHandleFromURL(_ url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }
        guard !parts.isEmpty else { return nil }

        // X / Twitter: /<username>/status/<id> or /<username>
        if host.contains("x.com") || host.contains("twitter.com") || host.contains("fxtwitter.com") || host.contains("vxtwitter.com") {
            let reserved: Set<String> = ["i", "home", "explore", "search", "notifications", "messages", "settings", "compose", "intent", "hashtag"]
            if !reserved.contains(parts[0].lowercased()) {
                return "@\(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "@")))"
            }
        }

        // Bluesky: /profile/<handle>/post/<rkey>
        if host.contains("bsky.app"), parts.count >= 2, parts[0] == "profile" {
            return "@\(parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "@")))"
        }

        // YouTube / TikTok / Threads / Medium channel handles: /@username
        if parts[0].hasPrefix("@"),
           host.contains("youtube.com") || host.contains("tiktok.com") || host.contains("threads.net") || host.contains("threads.com") || host.contains("medium.com") {
            return parts[0]
        }

        // Mastodon / Fediverse: /@user/123 or /users/user/statuses/123
        if parts[0].hasPrefix("@") {
            let handle = parts[0]
            return host.isEmpty ? handle : "\(handle)@\(host)"
        }
        if parts.count >= 2, parts[0] == "users" {
            return host.isEmpty ? "@\(parts[1])" : "@\(parts[1])@\(host)"
        }

        // GitHub: /<owner>/<repo>
        if host.contains("github.com") {
            let reserved: Set<String> = ["features", "explore", "topics", "trending", "collections", "events", "sponsors", "settings", "notifications", "login", "signup", "orgs", "marketplace"]
            if !reserved.contains(parts[0].lowercased()) {
                return "@\(parts[0])"
            }
        }

        // Instagram profile: /<handle> (excluding post/reel/stories)
        if host.contains("instagram.com") {
            if parts.count >= 3, parts[0] == "stories", parts[1] != "highlights" {
                return "@\(parts[1])"
            }
            let reserved: Set<String> = ["p", "reel", "reels", "stories", "explore", "accounts", "direct"]
            if !reserved.contains(parts[0].lowercased()) {
                return "@\(parts[0])"
            }
        }

        // Reddit: /u/<username> or /user/<username> or /r/<sub>
        if host.contains("reddit.com") {
            if parts.count >= 2, (parts[0] == "u" || parts[0] == "user") {
                return "u/\(parts[1])"
            }
            if parts.count >= 2, parts[0] == "r" {
                return "r/\(parts[1])"
            }
        }

        return nil
    }

    public static func extractAtHandleFromText(_ text: String) -> String? {
        // Matches `(@handle)` or standalone `@handle` (allowing domain suffix for Fediverse handles).
        let pattern = #"(?:^|[\s(])(@[A-Za-z0-9_.-]{2,64}(?:@[A-Za-z0-9.-]+\.[A-Za-z]{2,})?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    public static func extractReadablePlainText(from html: String) -> String {
        var cleaned = html
        let stripBlocks = [
            #"(?is)<script\b[^>]*>.*?</script>"#,
            #"(?is)<style\b[^>]*>.*?</style>"#,
            #"(?is)<noscript\b[^>]*>.*?</noscript>"#,
            #"(?is)<svg\b[^>]*>.*?</svg>"#,
            #"(?is)<!--.*?-->"#
        ]
        for pattern in stripBlocks {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        // Prefer <article> or <main> if substantial.
        if let article = firstMatch(pattern: #"(?is)<article\b[^>]*>(.*?)</article>"#, in: cleaned), article.count > 120 {
            cleaned = article
        } else if let main = firstMatch(pattern: #"(?is)<main\b[^>]*>(.*?)</main>"#, in: cleaned), main.count > 120 {
            cleaned = main
        }

        // Insert newlines on block boundaries before stripping tags.
        cleaned = cleaned.replacingOccurrences(
            of: #"(?is)</?(?:p|div|br|li|h[1-6]|blockquote|tr|article|section)[^>]*>"#,
            with: "\n",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(of: #"(?is)<[^>]+>"#, with: " ", options: .regularExpression)
        cleaned = decodeEntities(cleaned)

        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let joined = lines.joined(separator: "\n")
        return String(joined.prefix(40_000))
    }

    public static func decodeEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        // Numeric decimal & hex entities.
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#) {
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let fullRange = Range(match.range(at: 0), in: result),
                      let codeRange = Range(match.range(at: 1), in: result) else { continue }
                let codeStr = String(result[codeRange])
                let scalarValue: UInt32? = codeStr.lowercased().hasPrefix("x")
                    ? UInt32(codeStr.dropFirst(), radix: 16)
                    : UInt32(codeStr, radix: 10)
                if let val = scalarValue, let scalar = UnicodeScalar(val) {
                    result.replaceSubrange(fullRange, with: String(Character(scalar)))
                }
            }
        }
        return result
    }

    // MARK: - Private Helpers

    private static func extractMetaTags(from html: String) -> [String: String] {
        var map: [String: String] = [:]
        guard let tagRegex = try? NSRegularExpression(pattern: #"(?is)<meta\b([^>]+)/?>"#),
              let attrRegex = try? NSRegularExpression(pattern: #"(?is)([A-Za-z0-9:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#) else {
            return map
        }

        let nsHTML = html as NSString
        for match in tagRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let attrsStr = nsHTML.substring(with: match.range(at: 1))
            var attrs: [String: String] = [:]
            let nsAttrs = attrsStr as NSString
            for attrMatch in attrRegex.matches(in: attrsStr, range: NSRange(location: 0, length: nsAttrs.length)) {
                let key = nsAttrs.substring(with: attrMatch.range(at: 1)).lowercased()
                var val = ""
                for group in 2...4 {
                    let r = attrMatch.range(at: group)
                    if r.location != NSNotFound {
                        val = nsAttrs.substring(with: r)
                        break
                    }
                }
                attrs[key] = val
            }
            if let key = attrs["property"] ?? attrs["name"], let content = attrs["content"], !content.isEmpty {
                let lowerKey = key.lowercased()
                if map[lowerKey] == nil {
                    map[lowerKey] = decodeEntities(content)
                }
            }
        }
        return map
    }

    private static func extractCanonicalURL(from html: String, baseURL: URL) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?is)<link\b([^>]+)>"#) else { return nil }
        let nsHTML = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let attrs = nsHTML.substring(with: match.range(at: 1))
            if attrs.range(of: #"rel\s*=\s*["']?canonical["']?"#, options: [.regularExpression, .caseInsensitive]) != nil,
               let href = firstMatch(pattern: #"(?is)href\s*=\s*(?:"([^"]*)"|'([^']*)')"#, in: attrs) {
                return resolveURLString(href, baseURL: baseURL)
            }
        }
        return nil
    }

    private static func extractBodyImageURLs(from html: String, baseURL: URL) -> [String] {
        // Scope to <article> or <main> when available to avoid sidebar/footer clutter.
        let scope = firstMatch(pattern: #"(?is)<article\b[^>]*>(.*?)</article>"#, in: html)
            ?? firstMatch(pattern: #"(?is)<main\b[^>]*>(.*?)</main>"#, in: html)
            ?? html

        guard let imgRegex = try? NSRegularExpression(pattern: #"(?is)<img\b([^>]+)>"#) else { return [] }
        let nsScope = scope as NSString
        var urls: [String] = []
        for match in imgRegex.matches(in: scope, range: NSRange(location: 0, length: nsScope.length)) {
            let attrs = nsScope.substring(with: match.range(at: 1))
            if let src = firstMatch(pattern: #"(?is)(?:data-src|src)\s*=\s*(?:"([^"]+)"|'([^']+)')"#, in: attrs),
               !src.hasPrefix("data:"),
               let resolved = resolveURLString(src, baseURL: baseURL) {
                urls.append(resolved)
            }
        }
        return urls
    }

    private static func extractBodyVideoURLs(from html: String, baseURL: URL) -> [String] {
        guard let videoRegex = try? NSRegularExpression(pattern: #"(?is)<(video|source)\b([^>]+)>"#) else {
            return []
        }
        let nsHTML = html as NSString
        let videoExtensions = Set(["mp4", "mov", "m4v", "webm", "m3u8", "mpd"])
        return videoRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)).compactMap { match in
            let tag = nsHTML.substring(with: match.range(at: 1)).lowercased()
            let attrs = nsHTML.substring(with: match.range(at: 2))
            guard let src = firstMatch(
                pattern: #"(?is)(?:^|\s)(?:data-src|src)\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>]+))"#,
                in: attrs
            ), let resolved = resolveURLString(src, baseURL: baseURL) else { return nil }
            let ext = URL(string: resolved)?.pathExtension.lowercased() ?? ""
            let isVideoSource = attrs.range(of: #"(?i)\btype\s*=\s*["']?video/"#, options: .regularExpression) != nil
            return tag == "video" || isVideoSource || videoExtensions.contains(ext) ? resolved : nil
        }
    }

    private struct JSONLDExtract {
        var headline: String?
        var description: String?
        var articleBody: String?
        var authorHandle: String?
        var authorName: String?
        var datePublished: String?
        var imageURLs: [String] = []
    }

    private static func extractJSONLD(from html: String) -> JSONLDExtract {
        var result = JSONLDExtract()
        guard let regex = try? NSRegularExpression(pattern: #"(?is)<script[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#) else {
            return result
        }
        let nsHTML = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let jsonText = nsHTML.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = jsonText.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) else { continue }
            consumeJSONLDObject(parsed, into: &result)
        }
        return result
    }

    private static func consumeJSONLDObject(_ obj: Any, into out: inout JSONLDExtract) {
        if let array = obj as? [Any] {
            for item in array { consumeJSONLDObject(item, into: &out) }
            return
        }
        guard let dict = obj as? [String: Any] else { return }
        if let graph = dict["@graph"] {
            consumeJSONLDObject(graph, into: &out)
        }

        out.headline = out.headline ?? (dict["headline"] as? String)
        out.description = out.description ?? (dict["description"] as? String)
        out.articleBody = out.articleBody ?? (dict["articleBody"] as? String)
        out.datePublished = out.datePublished ?? (dict["datePublished"] as? String)

        if let author = dict["author"] ?? dict["creator"] {
            extractAuthor(from: author, into: &out)
        }

        if let image = dict["image"] {
            if let str = image as? String {
                out.imageURLs.append(str)
            } else if let imgDict = image as? [String: Any], let url = imgDict["url"] as? String {
                out.imageURLs.append(url)
            } else if let arr = image as? [Any] {
                for item in arr {
                    if let s = item as? String { out.imageURLs.append(s) }
                    else if let d = item as? [String: Any], let u = d["url"] as? String { out.imageURLs.append(u) }
                }
            }
        }
    }

    private static func extractAuthor(from author: Any, into out: inout JSONLDExtract) {
        if let arr = author as? [Any], let first = arr.first {
            extractAuthor(from: first, into: &out)
            return
        }
        if let str = author as? String {
            out.authorName = out.authorName ?? str
            return
        }
        guard let dict = author as? [String: Any] else { return }
        out.authorName = out.authorName ?? (dict["name"] as? String)
        if let alt = dict["alternateName"] as? String {
            out.authorHandle = out.authorHandle ?? alt
        } else if let identifier = dict["identifier"] as? String {
            out.authorHandle = out.authorHandle ?? identifier
        } else if let authorURL = (dict["url"] as? String).flatMap(URL.init(string:)) {
            out.authorHandle = out.authorHandle ?? inferHandleFromURL(authorURL)
        }
    }

    private static func extractTagContent(tag: String, in html: String) -> String? {
        firstMatch(pattern: "(?is)<\(tag)\\b[^>]*>(.*?)</\(tag)>", in: html)
    }

    private static func firstMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        for group in 1..<match.numberOfRanges {
            let range = match.range(at: group)
            if range.location != NSNotFound, let swiftRange = Range(range, in: text) {
                return String(text[swiftRange])
            }
        }
        return nil
    }

    private static func resolveURLString(_ raw: String, baseURL: URL) -> String? {
        let trimmed = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("data:") else { return nil }
        if let url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return url.absoluteString
        }
        return nil
    }

    private static func isLikelyChromeOrPixel(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        let noise = ["favicon", "apple-touch-icon", "1x1", "pixel", "spacer", "badge", "emoji", "/static/images/sprite"]
        return noise.contains { lower.contains($0) }
    }

    private static func extractDisplayNameBeforeHandle(in title: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^(.+?)\s*\(@[A-Za-z0-9_.-]+"#),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let range = Range(match.range(at: 1), in: title) else {
            return nil
        }
        let name = String(title[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func parseISODate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    private static func firstNonEmpty(_ values: [String?]) -> String? {
        for value in values {
            if let value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}
