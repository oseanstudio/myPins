// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import UniformTypeIdentifiers

public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case image
    case video
    case audio
    case document
}

public enum ArchiveStatus: String, Codable, Sendable, CaseIterable {
    case complete
    case partial
    case offlineLinkOnly
}

public struct ArchivedMedia: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var originalURL: String
    /// Relative encrypted blob filename inside `<vault>/media/` (e.g. `<sha256>.media.enc`).
    public var encryptedFilename: String
    public var mimeType: String
    public var kind: MediaKind
    public var byteSize: Int
    public var sha256: String
    public var altText: String?
    public var durationSeconds: Double?
    public var createdAt: Date?
    public var coverSeconds: Double?
    public var filename: String?

    public init(
        id: UUID = UUID(),
        originalURL: String,
        encryptedFilename: String,
        mimeType: String,
        kind: MediaKind = .image,
        byteSize: Int,
        sha256: String,
        altText: String? = nil,
        filename: String? = nil
    ) {
        self.id = id
        self.originalURL = originalURL
        self.encryptedFilename = encryptedFilename
        self.mimeType = mimeType
        self.kind = kind
        self.byteSize = byteSize
        self.sha256 = sha256
        self.altText = altText
        self.filename = filename
    }
}

extension ArchivedMedia {
    static func validBase(_ value: String) -> Bool {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 192 &&
            value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
    }

    @discardableResult mutating func rename(_ base: String) -> Bool {
        guard Self.validBase(base), !base.hasPrefix(".") else { return false }
        let old = (filename ?? "") as NSString
        let ext = old.pathExtension.isEmpty ? (UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "") : old.pathExtension
        guard ext.utf8.count <= 32, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        filename = ext.isEmpty || base.lowercased().hasSuffix("." + ext.lowercased()) ? base : base + "." + ext
        return true
    }
}

public struct Clip: Codable, Identifiable, Hashable, Sendable {
    public static let clipboardImageURL = "https://clipboard.local/image"
    public static let clipboardFileURL = "https://clipboard.local/file"
    public static let clipboardTextURL = "https://clipboard.local/text"
    public static let pastedImageSource = "clipboard://pasted"
    public static let attachmentFileSource = "clipboard://file"

    public let id: UUID
    public var url: String
    public var title: String
    public var postText: String
    public var rawExtractedText: String
    /// Normalized uploader handle, e.g. `@basicappleguy` or `@user@mastodon.social`.
    public var uploaderHandle: String?
    public var uploaderDisplayName: String?
    public var platform: String
    public var publishedAt: Date?
    public internal(set) var savedAt: Date
    public var updatedAt: Date
    public var media: [ArchivedMedia]
    var websiteSnapshot: ArchivedMedia?
    var linkAppearance: LinkAppearance?
    // Current attachment ID -> immutable original. Keep originals out of ordinary share/export actions.
    var imageOriginals: [String:ArchivedMedia]?
    var storedMedia: [ArchivedMedia] {
        media + (imageOriginals.map { Array($0.values) } ?? []) + [websiteSnapshot].compactMap { $0 }
    }
    public var tags: [String]
    public var folder: String?
    public var stackPath: [String]?
    public var additionalFolders: [String]?
    public var context: String?
    public var sourceLinks: [String]?
    public var visual: VisualInfo?
    public var trashedAt: Date?
    public var notes: String
    public var isFavorite: Bool
    public var isArchived: Bool
    public var archiveStatus: ArchiveStatus
    /// Older vault entries have no record of how their metadata was extracted.
    public var usedStructuredExtraction: Bool?

    public init(
        id: UUID = UUID(),
        url: String,
        title: String = "",
        postText: String = "",
        rawExtractedText: String = "",
        uploaderHandle: String? = nil,
        uploaderDisplayName: String? = nil,
        platform: String = "web",
        publishedAt: Date? = nil,
        savedAt: Date = Date(),
        updatedAt: Date = Date(),
        media: [ArchivedMedia] = [],
        tags: [String] = [],
        notes: String = "",
        isFavorite: Bool = false,
        isArchived: Bool = false,
        archiveStatus: ArchiveStatus = .complete,
        usedStructuredExtraction: Bool? = nil,
        folder: String? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.postText = postText
        self.rawExtractedText = rawExtractedText
        self.uploaderHandle = Self.normalizeHandle(uploaderHandle)
        self.uploaderDisplayName = uploaderDisplayName
        self.platform = platform
        self.publishedAt = publishedAt
        self.savedAt = savedAt
        self.updatedAt = updatedAt
        self.media = media
        self.tags = tags
        self.folder = folder
        self.notes = notes
        self.isFavorite = isFavorite
        self.isArchived = isArchived
        self.archiveStatus = archiveStatus
        self.usedStructuredExtraction = usedStructuredExtraction
    }

    public static func normalizeHandle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("@") || trimmed.hasPrefix("u/") || trimmed.hasPrefix("r/") {
            return trimmed
        }
        return "@\(trimmed)"
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let textTrimmed = postText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !textTrimmed.isEmpty {
            return String(textTrimmed.prefix(120))
        }
        return url
    }

    /// Heuristic media richness: video > GIF > images > nothing.
    /// Used by the Smart sort to surface visually rich clips.
    public var mediaRichness: Int {
        let stillImages = media.lazy.filter { $0.kind == .image && $0.mimeType.lowercased() != "image/gif" }
        return (hasVideo ? 40 : 0) + (hasGIF ? 30 : 0) + stillImages.prefix(4).count * 5
    }

    /// Whether any archived media item is a video.
    public var hasVideo: Bool { media.contains { $0.kind == .video } }
    /// Whether any archived media item is an animated GIF.
    public var hasGIF: Bool { media.contains { $0.mimeType.lowercased() == "image/gif" } }
}

public enum ClipFilter: String, Sendable, CaseIterable, Identifiable {
    case all = "All"
    case inbox = "Inbox"
    case favorites = "Favorites"
    case links = "Links"
    case colors = "Colors"
    case notes = "Notes"
    case withMedia = "Media"
    case archived = "Archived"
    case trash = "Trash"

    public var localizedTitle: String { AppLanguage.text(rawValue) }
    public var id: String { rawValue }
}
