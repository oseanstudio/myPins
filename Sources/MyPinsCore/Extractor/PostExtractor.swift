// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public struct HTTPResponseData: Sendable {
    public let data: Data
    public let statusCode: Int
    public let mimeType: String?
    public let finalURL: URL
    let retryAfter: String?

    public init(data: Data, statusCode: Int, mimeType: String?, finalURL: URL, retryAfter: String? = nil) {
        self.data = data
        self.statusCode = statusCode
        self.mimeType = mimeType
        self.finalURL = finalURL
        self.retryAfter = retryAfter
    }
}

public protocol HTTPClient: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> HTTPResponseData
}

public final class URLSessionHTTPClient: HTTPClient, @unchecked Sendable {
    private let session: URLSession

    public init(timeoutSeconds: TimeInterval = 20) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds * 2
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            "Accept": "text/html,application/xhtml+xml,application/json;q=0.9,image/*,*/*;q=0.8"
        ]
        self.session = URLSession(configuration: config)
    }

    func streamPart(_ url: URL, headers: [String:String], maximum: Int) async throws -> HTTPResponseData {
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = headers
        request.httpShouldHandleCookies = false
        let (file, response) = try await session.download(for: request, delegate: StreamRedirects(maximum: maximum))
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, let final = http.url,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= maximum else {
            throw StreamError.tooLarge
        }
        if let range = headers["Range"] {
            let prefix = range.replacingOccurrences(of: "bytes=", with: "bytes ") + "/"
            guard http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix(prefix) == true else { throw StreamError.invalid }
        }
        return HTTPResponseData(data: try Data(contentsOf: file), statusCode: http.statusCode, mimeType: http.mimeType, finalURL: final)
    }

    public func get(_ url: URL, headers: [String: String] = [:]) async throws -> HTTPResponseData {
        var request = URLRequest(url: url)
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return HTTPResponseData(data: data, statusCode: 200, mimeType: response.mimeType, finalURL: response.url ?? url)
        }
        return HTTPResponseData(
            data: data,
            statusCode: http.statusCode,
            mimeType: http.mimeType,
            finalURL: http.url ?? url, retryAfter: http.value(forHTTPHeaderField: "Retry-After")
        )
    }
}

public struct ExtractionOptions: Sendable {
    public var maxImagesPerPost: Int
    public var maxMediaBytes: Int
    public var enablePlatformAPIFallbacks: Bool

    public init(
        maxImagesPerPost: Int = 12,
        maxMediaBytes: Int = 50 * 1024 * 1024,
        enablePlatformAPIFallbacks: Bool = true
    ) {
        self.maxImagesPerPost = maxImagesPerPost
        self.maxMediaBytes = maxMediaBytes
        self.enablePlatformAPIFallbacks = enablePlatformAPIFallbacks
    }
}

public struct PreviewMediaItem: Identifiable, Sendable {
    public let id: UUID
    public let originalURL: String
    public let data: Data
    public let mimeType: String
    public let kind: MediaKind
    public let altText: String?

    public init(
        id: UUID = UUID(),
        originalURL: String,
        data: Data,
        mimeType: String,
        kind: MediaKind,
        altText: String? = nil
    ) {
        self.id = id
        self.originalURL = originalURL
        self.data = data
        self.mimeType = mimeType
        self.kind = kind
        self.altText = altText
    }
}

public struct LivePostPreview: Sendable {
    public let draft: ExtractedPostDraft
    public let media: [PreviewMediaItem]

    public init(draft: ExtractedPostDraft, media: [PreviewMediaItem]) {
        self.draft = draft
        self.media = media
    }
}

public struct ExtractedPostDraft: Sendable {
    public var url: String
    public var title: String
    public var postText: String
    public var rawExtractedText: String
    public var uploaderHandle: String?
    public var uploaderDisplayName: String?
    public var platform: String
    public var publishedAt: Date?
    public var mediaCandidates: [MediaCandidate]
    public var archiveStatus: ArchiveStatus
    public var usedStructuredExtraction: Bool = false
    var retryAfter: Date? = nil
    var retrySuppressed = false

    public struct MediaCandidate: Sendable, Hashable {
        public let url: String
        public let kind: MediaKind
        public let altText: String?

        public init(url: String, kind: MediaKind = .image, altText: String? = nil) {
            self.url = url
            self.kind = kind
            self.altText = altText
        }
    }
}

public enum PostExtractorError: Error, LocalizedError {
    case invalidURL(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Could not parse a valid http/https URL from: \(raw)"
        }
    }
}

/// Platform-aware post, `@username`, text, and media extractor.
/// Works offline-resiliently: if a site blocks scraping, it still preserves the URL,
/// `@username` parsed from the URL, and any user-attached clipboard image/notes.
public final class PostExtractor: Sendable {
    private let http: HTTPClient

    func archiveMovie(_ url: URL, height: Int, limit: Int, vault: EncryptedVault) async -> ArchivedMedia? {
        guard let bytes = await YouTubeMovie.download(url.absoluteString, height: height, limit: limit, http: http),
              !Task.isCancelled else { return nil }
        return try? await vault.storeMedia(data: bytes, originalURL: url.absoluteString, mimeType: "video/mp4",
                                           kind: .video, originalFilename: "YouTube.mp4")
    }

    public init(http: HTTPClient = URLSessionHTTPClient()) {
        self.http = http
    }

    public static func normalizeInputURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // If user pasted text containing a URL, pull out the first http(s) URL.
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if let match = detector.firstMatch(in: trimmed, range: range),
               let url = match.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                return url
            }
        }

        if !trimmed.contains("://"), trimmed.contains("."), !trimmed.contains(where: \.isWhitespace),
           let url = URL(string: "https://\(trimmed)"), let host = url.host, !host.isEmpty {
            return url
        }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return url
        }
        return nil
    }

    public func extractPost(from rawInput: String, options: ExtractionOptions = ExtractionOptions()) async throws -> ExtractedPostDraft {
        guard let url = Self.normalizeInputURL(rawInput) else {
            throw PostExtractorError.invalidURL(rawInput)
        }

        let platform = HTMLMetadataParser.inferPlatform(from: url)
        let urlHandle = HTMLMetadataParser.inferHandleFromURL(url)

        // 1. Try platform-specific structured extractors first when enabled.
        if options.enablePlatformAPIFallbacks {
            if platform == "bsky.app", let bsky = await fetchBlueskyPost(url: url) {
                return bsky
            }
            if platform == "x.com", let fx = await fetchXPost(url: url) {
                return fx
            }
            if platform == "reddit.com", let reddit = await fetchRedditPost(url: url) {
                return reddit
            }
            if platform == "youtube.com", let yt = await fetchYouTubePost(url: url) {
                return yt
            }
            if let masto = await fetchMastodonStatus(url: url) {
                return masto
            }
        }

        // 2. Fetch HTML directly & parse OpenGraph / Twitter Cards / JSON-LD / <img> / readable text.
        do {
            let response = try await http.get(url, headers: [:])
            if response.statusCode == 429, CaptureService.match(url) == .instagram {
                var draft = Self.linkOnlyDraft(for: url)
                draft.retryAfter = CaptureRetry.deadline(response.retryAfter, now: Date())
                draft.retrySuppressed = draft.retryAfter == nil
                return draft
            }
            if (200..<400).contains(response.statusCode) {
                let mime = response.mimeType?.lowercased() ?? ""
                if mime.hasPrefix("image/") || mime.hasPrefix("video/") || StreamCapture.isPlaylist(response) {
                    let kind: MediaKind = mime.hasPrefix("image/") ? .image : .video
                    return ExtractedPostDraft(
                        url: response.finalURL.absoluteString,
                        title: response.finalURL.lastPathComponent,
                        postText: "",
                        rawExtractedText: response.finalURL.absoluteString,
                        uploaderHandle: urlHandle,
                        uploaderDisplayName: nil,
                        platform: platform,
                        publishedAt: nil,
                        mediaCandidates: [ExtractedPostDraft.MediaCandidate(url: response.finalURL.absoluteString, kind: kind)],
                        archiveStatus: .complete
                    )
                }

                let html = String(data: response.data, encoding: .utf8)
                    ?? String(data: response.data, encoding: .isoLatin1)
                    ?? ""
                let meta = HTMLMetadataParser.parse(html: html, baseURL: response.finalURL)
                // Prefer playable videos & GIFs first, followed by images.
                var media = meta.videoURLs.map { ExtractedPostDraft.MediaCandidate(url: $0, kind: .video) }
                media.append(contentsOf: meta.imageURLs.map { ExtractedPostDraft.MediaCandidate(url: $0, kind: .image) })

                let hasContent = !meta.title.isEmpty || !meta.description.isEmpty || !media.isEmpty
                return ExtractedPostDraft(
                    url: meta.canonicalURL ?? response.finalURL.absoluteString,
                    title: meta.title,
                    postText: meta.description,
                    rawExtractedText: meta.bodyText.isEmpty ? meta.description : meta.bodyText,
                    uploaderHandle: meta.uploaderHandle ?? urlHandle,
                    uploaderDisplayName: meta.uploaderDisplayName,
                    platform: platform,
                    publishedAt: meta.publishedAt,
                    mediaCandidates: media,
                    archiveStatus: hasContent ? .complete : .partial
                )
            }
        } catch {
            // Network/TLS/timeout failure falls through to offline link-only fallback.
        }

        return Self.linkOnlyDraft(for: url)
    }

    static func linkOnlyDraft(for url: URL) -> ExtractedPostDraft {
        ExtractedPostDraft(
            url: url.absoluteString,
            title: url.host ?? url.absoluteString,
            postText: "",
            rawExtractedText: url.absoluteString,
            uploaderHandle: HTMLMetadataParser.inferHandleFromURL(url),
            uploaderDisplayName: nil,
            platform: HTMLMetadataParser.inferPlatform(from: url),
            publishedAt: nil,
            mediaCandidates: [],
            archiveStatus: .offlineLinkOnly
        )
    }

    public func downloadPreviewMedia(
        candidates: [ExtractedPostDraft.MediaCandidate],
        options: ExtractionOptions = ExtractionOptions(),
        includeStreams: Bool = true
    ) async -> [PreviewMediaItem] {
        var items: [PreviewMediaItem] = []
        var seenURLs = Set<String>()

        let candidatesByPriority = candidates.enumerated().sorted {
            let left = Self.mediaPriority(kind: $0.element.kind, url: $0.element.url)
            let right = Self.mediaPriority(kind: $1.element.kind, url: $1.element.url)
            return left == right ? $0.offset < $1.offset : left < right
        }
        for (_, candidate) in candidatesByPriority {
            guard !Task.isCancelled else { break }
            guard items.count < options.maxImagesPerPost else { break }
            guard let url = URL(string: candidate.url),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  seenURLs.insert(candidate.url).inserted else { continue }

            do {
                let response = try await http.get(url, headers: [:])
                guard (200..<300).contains(response.statusCode),
                      !response.data.isEmpty,
                      response.data.count <= options.maxMediaBytes else { continue }

                if StreamCapture.isPlaylist(response) {
                    guard includeStreams, candidate.kind == .video else { continue }
                    let movie = try await StreamCapture(http: http, limit: options.maxMediaBytes).movie(response)
                    items.append(PreviewMediaItem(originalURL: candidate.url, data: movie, mimeType: "video/mp4",
                                                  kind: .video, altText: candidate.altText))
                    continue
                }
                guard let detected = detectMediaType(
                    data: response.data,
                    reportedMime: response.mimeType,
                    url: response.finalURL
                ) else { continue }

                items.append(PreviewMediaItem(
                    originalURL: candidate.url,
                    data: response.data,
                    mimeType: detected.mime,
                    kind: detected.kind,
                    altText: candidate.altText
                ))
            } catch {
                continue
            }
        }
        return items.enumerated().sorted {
            let left = Self.mediaPriority(kind: $0.element.kind, mime: $0.element.mimeType)
            let right = Self.mediaPriority(kind: $1.element.kind, mime: $1.element.mimeType)
            return left == right ? $0.offset < $1.offset : left < right
        }.map { $0.element }
    }

    private static func mediaPriority(kind: MediaKind, mime: String? = nil, url: String? = nil) -> Int {
        if kind == .video { return 0 }
        if mime == "image/gif" || url.flatMap({ URL(string: $0)?.pathExtension.lowercased() }) == "gif" { return 1 }
        return 2
    }

    public func downloadAndEncryptMedia(
        candidates: [ExtractedPostDraft.MediaCandidate],
        into vault: EncryptedVault,
        options: ExtractionOptions = ExtractionOptions()
    ) async -> [ArchivedMedia] {
        let items = await downloadPreviewMedia(candidates: candidates, options: options)
        var saved: [ArchivedMedia] = []
        for item in items {
            if let archived = try? await vault.storeMedia(
                data: item.data,
                originalURL: item.originalURL,
                mimeType: item.mimeType,
                kind: item.kind,
                altText: item.altText
            ) {
                saved.append(archived)
            }
        }
        return saved
    }

    // MARK: - Platform Enrichers

    private func fetchBlueskyPost(url: URL) async -> ExtractedPostDraft? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[0] == "profile", parts[2] == "post" else { return nil }
        let handle = parts[1]
        let rkey = parts[3]
        var comps = URLComponents(string: "https://public.api.bsky.app/xrpc/app.bsky.feed.getPostThread")
        comps?.queryItems = [
            URLQueryItem(name: "uri", value: "at://\(handle)/app.bsky.feed.post/\(rkey)"),
            URLQueryItem(name: "depth", value: "0")
        ]
        guard let apiURL = comps?.url,
              let response = try? await http.get(apiURL, headers: ["Accept": "application/json"]),
              response.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let thread = root["thread"] as? [String: Any],
              let post = thread["post"] as? [String: Any] else {
            return nil
        }

        let author = post["author"] as? [String: Any]
        let authorHandle = (author?["handle"] as? String).map { "@\($0)" } ?? "@\(handle)"
        let displayName = author?["displayName"] as? String
        let record = post["record"] as? [String: Any]
        let text = (record?["text"] as? String) ?? ""
        let createdAt = (record?["createdAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }

        var candidates: [ExtractedPostDraft.MediaCandidate] = []
        if let embed = post["embed"] as? [String: Any] {
            collectBlueskyMedia(from: embed, into: &candidates)
        }

        return ExtractedPostDraft(
            url: url.absoluteString,
            title: displayName ?? authorHandle,
            postText: text,
            rawExtractedText: text,
            uploaderHandle: authorHandle,
            uploaderDisplayName: displayName,
            platform: "bsky.app",
            publishedAt: createdAt,
            mediaCandidates: candidates,
            archiveStatus: .complete,
            usedStructuredExtraction: true
        )
    }

    private func collectBlueskyMedia(from embed: [String: Any], into candidates: inout [ExtractedPostDraft.MediaCandidate]) {
        if let images = embed["images"] as? [[String: Any]] {
            for img in images {
                if let fullsize = img["fullsize"] as? String ?? img["thumb"] as? String {
                    candidates.append(.init(url: fullsize, kind: .image, altText: img["alt"] as? String))
                }
            }
        }
        if let playlist = embed["playlist"] as? String {
            candidates.append(.init(url: playlist, kind: .video))
        }
        if let thumb = embed["thumbnail"] as? String {
            candidates.append(.init(url: thumb, kind: .image, altText: embed["alt"] as? String))
        }
        if let nested = embed["media"] as? [String: Any] {
            collectBlueskyMedia(from: nested, into: &candidates)
        }
    }

    private func fetchXPost(url: URL) async -> ExtractedPostDraft? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[1] == "status" else { return nil }
        let user = parts[0]
        let statusID = parts[2]
        guard statusID.allSatisfy(\.isASCII), statusID.allSatisfy(\.isNumber),
              let tweet = await fetchFxTwitterStatus(user: user, statusID: statusID) else { return nil }

        let author = tweet["author"] as? [String: Any]
        let screenName = (author?["screen_name"] as? String) ?? user
        let displayName = author?["name"] as? String
        let text = (tweet["text"] as? String) ?? ""

        var candidates: [ExtractedPostDraft.MediaCandidate] = []
        if let media = tweet["media"] as? [String: Any] {
            if let photos = media["photos"] as? [[String: Any]] {
                for photo in photos {
                    if let imgURL = photo["url"] as? String {
                        candidates.append(.init(url: imgURL, kind: .image, altText: photo["altText"] as? String))
                    }
                }
            }
            if let videos = media["videos"] as? [[String: Any]] {
                for video in videos {
                    let variants = (video["formats"] as? [[String: Any]] ?? [])
                        + (video["variants"] as? [[String: Any]] ?? [])
                    let bestMP4 = variants
                        .filter {
                            $0["url"] is String && ($0["container"] as? String == "mp4" || $0["content_type"] as? String == "video/mp4")
                        }
                        .max { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
                    let defaultURL = video["url"] as? String
                    if let videoURL = (bestMP4?["url"] as? String) ?? defaultURL {
                        candidates.append(.init(url: videoURL, kind: .video))
                    } else if let thumb = video["thumbnail_url"] as? String {
                        candidates.append(.init(url: thumb, kind: .image))
                    }
                }
            }
        }

        return ExtractedPostDraft(
            url: (tweet["url"] as? String) ?? url.absoluteString,
            title: displayName.map { "\($0) (@\(screenName))" } ?? "@\(screenName)",
            postText: text,
            rawExtractedText: text,
            uploaderHandle: "@\(screenName)",
            uploaderDisplayName: displayName,
            platform: "x.com",
            publishedAt: (tweet["created_timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) },
            mediaCandidates: candidates,
            archiveStatus: .complete,
            usedStructuredExtraction: true
        )
    }

    private func fetchFxTwitterStatus(user: String, statusID: String) async -> [String: Any]? {
        let paths = [("/2/status/\(statusID)", "status"), ("/\(user)/status/\(statusID)", "tweet")]
        for (path, resultKey) in paths {
            guard !Task.isCancelled else { return nil }
            guard let apiURL = URL(string: "https://api.fxtwitter.com\(path)"),
                  let response = try? await http.get(apiURL, headers: ["Accept": "application/json"]),
                  response.statusCode == 200,
                  let payload = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                  let tweet = payload[resultKey] as? [String: Any],
                  (tweet["type"] as? String) != "tombstone" else { continue }
            return tweet
        }
        return nil
    }

    private func fetchMastodonStatus(url: URL) async -> ExtractedPostDraft? {
        guard let host = url.host else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        let statusID: String? = if parts.count >= 2, parts[0].hasPrefix("@") {
            parts[1]
        } else if parts.count >= 4, parts[0] == "users", parts[2] == "statuses" {
            parts[3]
        } else {
            nil
        }
        guard let statusID,
              statusID.allSatisfy(\.isNumber),
              let apiURL = URL(string: "https://\(host)/api/v1/statuses/\(statusID)"),
              let response = try? await http.get(apiURL, headers: ["Accept": "application/json"]),
              response.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            return nil
        }

        let account = json["account"] as? [String: Any]
        let acct = (account?["acct"] as? String).map { $0.contains("@") ? "@\($0)" : "@\($0)@\(host)" }
        let displayName = account?["display_name"] as? String
        let htmlContent = (json["content"] as? String) ?? ""
        let plainText = HTMLMetadataParser.extractReadablePlainText(from: htmlContent)

        var candidates: [ExtractedPostDraft.MediaCandidate] = []
        if let attachments = json["media_attachments"] as? [[String: Any]] {
            for att in attachments {
                let type = (att["type"] as? String) ?? "image"
                if type == "video" || type == "gifv" {
                    if let videoURL = att["url"] as? String {
                        candidates.append(.init(url: videoURL, kind: .video, altText: att["description"] as? String))
                    } else if let previewURL = att["preview_url"] as? String {
                        candidates.append(.init(url: previewURL, kind: .image, altText: att["description"] as? String))
                    }
                } else if let mediaURL = att["url"] as? String ?? att["preview_url"] as? String {
                    candidates.append(.init(url: mediaURL, kind: .image, altText: att["description"] as? String))
                }
            }
        }

        return ExtractedPostDraft(
            url: (json["url"] as? String) ?? url.absoluteString,
            title: displayName ?? acct ?? host,
            postText: plainText,
            rawExtractedText: plainText,
            uploaderHandle: acct ?? HTMLMetadataParser.inferHandleFromURL(url),
            uploaderDisplayName: displayName,
            platform: host,
            publishedAt: (json["created_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
            mediaCandidates: candidates,
            archiveStatus: .complete,
            usedStructuredExtraction: true
        )
    }

    private func fetchRedditPost(url: URL) async -> ExtractedPostDraft? {
        guard url.path.contains("/comments/") else { return nil }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let path = comps?.path, !path.hasSuffix(".json") {
            comps?.path = path.hasSuffix("/") ? "\(path).json" : "\(path)/.json"
        }
        comps?.queryItems = [URLQueryItem(name: "raw_json", value: "1")]
        guard let apiURL = comps?.url,
              let response = try? await http.get(apiURL, headers: ["Accept": "application/json"]),
              response.statusCode == 200,
              let listings = try? JSONSerialization.jsonObject(with: response.data) as? [[String: Any]],
              let firstData = listings.first?["data"] as? [String: Any],
              let children = firstData["children"] as? [[String: Any]],
              let post = children.first?["data"] as? [String: Any] else {
            return nil
        }

        let title = (post["title"] as? String) ?? ""
        let selftext = (post["selftext"] as? String) ?? ""
        let author = post["author"] as? String
        let subreddit = post["subreddit"] as? String

        var candidates: [ExtractedPostDraft.MediaCandidate] = []
        if let mediaMeta = post["media_metadata"] as? [String: [String: Any]] {
            for item in mediaMeta.values {
                if let s = item["s"] as? [String: Any], let imgURL = s["u"] as? String {
                    candidates.append(.init(url: HTMLMetadataParser.decodeEntities(imgURL), kind: .image))
                }
            }
        }
        if let dest = post["url_overridden_by_dest"] as? String,
           ["jpg", "jpeg", "png", "webp", "gif"].contains(URL(string: dest)?.pathExtension.lowercased() ?? "") {
            candidates.append(.init(url: dest, kind: .image))
        }
        if let secureMedia = post["secure_media"] as? [String: Any],
           let redditVideo = secureMedia["reddit_video"] as? [String: Any],
           let fallbackURL = redditVideo["fallback_url"] as? String {
            candidates.append(.init(url: HTMLMetadataParser.decodeEntities(fallbackURL), kind: .video))
        }
        if let preview = post["preview"] as? [String: Any] {
            if let videoPreview = preview["reddit_video_preview"] as? [String: Any],
               let fallbackURL = videoPreview["fallback_url"] as? String {
                candidates.append(.init(url: HTMLMetadataParser.decodeEntities(fallbackURL), kind: .video))
            }
            if let images = preview["images"] as? [[String: Any]] {
                for img in images {
                    if let source = img["source"] as? [String: Any], let imgURL = source["url"] as? String {
                        candidates.append(.init(url: HTMLMetadataParser.decodeEntities(imgURL), kind: .image))
                    }
                }
            }
        }

        return ExtractedPostDraft(
            url: url.absoluteString,
            title: title,
            postText: selftext,
            rawExtractedText: [title, selftext, subreddit.map { "r/\($0)" }].compactMap { $0 }.joined(separator: "\n"),
            uploaderHandle: author.map { "u/\($0)" },
            uploaderDisplayName: subreddit.map { "r/\($0)" },
            platform: "reddit.com",
            publishedAt: (post["created_utc"] as? Double).map { Date(timeIntervalSince1970: $0) },
            mediaCandidates: candidates,
            archiveStatus: .complete,
            usedStructuredExtraction: true
        )
    }

    private func fetchYouTubePost(url: URL) async -> ExtractedPostDraft? {
        var comps = URLComponents(string: "https://www.youtube.com/oembed")
        comps?.queryItems = [
            URLQueryItem(name: "url", value: url.absoluteString),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let apiURL = comps?.url,
              let response = try? await http.get(apiURL, headers: ["Accept": "application/json"]),
              response.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            return nil
        }

        let title = (json["title"] as? String) ?? ""
        let authorName = json["author_name"] as? String
        let authorURL = (json["author_url"] as? String).flatMap(URL.init(string:))
        let handle = authorURL.flatMap { HTMLMetadataParser.inferHandleFromURL($0) }
            ?? authorName.map { "@\($0.replacingOccurrences(of: " ", with: ""))" }

        var candidates: [ExtractedPostDraft.MediaCandidate] = []
        if let thumb = json["thumbnail_url"] as? String {
            let hdThumb = thumb.replacingOccurrences(of: "hqdefault.jpg", with: "maxresdefault.jpg")
            if hdThumb != thumb {
                candidates.append(.init(url: hdThumb, kind: .image))
            }
            candidates.append(.init(url: thumb, kind: .image))
        }

        return ExtractedPostDraft(
            url: url.absoluteString,
            title: title,
            postText: authorName.map { "Video by \($0)" } ?? "",
            rawExtractedText: [title, authorName, handle].compactMap { $0 }.joined(separator: "\n"),
            uploaderHandle: handle,
            uploaderDisplayName: authorName,
            platform: "youtube.com",
            publishedAt: nil,
            mediaCandidates: candidates,
            archiveStatus: .complete,
            usedStructuredExtraction: true
        )
    }

    private func detectMediaType(data: Data, reportedMime: String?, url: URL) -> (mime: String, kind: MediaKind)? {
        let bytes = [UInt8](data.prefix(16))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return ("image/png", .image) }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return ("image/jpeg", .image) }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return ("image/gif", .image) }
        if bytes.count >= 12,
           Array(bytes[0..<4]) == [0x52, 0x49, 0x46, 0x46],
           Array(bytes[8..<12]) == [0x57, 0x45, 0x42, 0x50] {
            return ("image/webp", .image)
        }
        // MP4 / QuickTime MOV ISO BMFF (`ftyp` box at offset 4)
        if bytes.count >= 12, Array(bytes[4..<8]) == [0x66, 0x74, 0x79, 0x70] {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if brand.hasPrefix("qt") {
                return ("video/quicktime", .video)
            }
            switch brand {
            case "avif", "avis": return ("image/avif", .image)
            case "heic", "heix", "hevc", "hevx": return ("image/heic", .image)
            case "mif1", "msf1": return ("image/heif", .image)
            default: break
            }
            return ("video/mp4", .video)
        }
        // WebM is an EBML document. Matroska starts with the same signature.
        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) {
            if data.prefix(4096).range(of: Data("webm".utf8)) != nil
                || reportedMime?.lowercased() == "video/webm" || url.pathExtension.lowercased() == "webm" {
                return ("video/webm", .video)
            }
            return ("video/x-matroska", .video)
        }

        if let mime = reportedMime?.lowercased() {
            if mime.hasPrefix("image/") {
                if mime.contains("svg") {
                    let prefixText = String(data: data.prefix(120), encoding: .utf8)?.lowercased() ?? ""
                    return prefixText.contains("<svg") ? ("image/svg+xml", .image) : nil
                }
                return (mime, .image)
            }
            if mime.hasPrefix("video/") {
                return (mime, .video)
            }
        }

        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp4", "m4v": return ("video/mp4", .video)
        case "mov": return ("video/quicktime", .video)
        case "webm": return ("video/webm", .video)
        case "gif": return ("image/gif", .image)
        default: return nil
        }
    }
}
