// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import UniformTypeIdentifiers

public struct AppPreferences: Codable, Sendable {
    public var customVaultPath: String?
    public var useICloudDrive: Bool
    public var enablePlatformAPIFallbacks: Bool
    public var maxImagesPerPost: Int
    public var sortMode: SortMode

    private enum CodingKeys: String, CodingKey {
        case customVaultPath, useICloudDrive, enablePlatformAPIFallbacks, maxImagesPerPost, sortMode
    }

    public init(
        customVaultPath: String? = nil,
        useICloudDrive: Bool = false,
        enablePlatformAPIFallbacks: Bool = true,
        maxImagesPerPost: Int = 12,
        sortMode: SortMode = .smart
    ) {
        self.customVaultPath = customVaultPath
        self.useICloudDrive = useICloudDrive
        self.enablePlatformAPIFallbacks = enablePlatformAPIFallbacks
        self.maxImagesPerPost = maxImagesPerPost
        self.sortMode = SortMode.browseModes.contains(sortMode) ? sortMode : .smart
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppPreferences()
        customVaultPath = try values.decodeIfPresent(String.self, forKey: .customVaultPath)
        useICloudDrive = try values.decodeIfPresent(Bool.self, forKey: .useICloudDrive) ?? defaults.useICloudDrive
        enablePlatformAPIFallbacks = try values.decodeIfPresent(Bool.self, forKey: .enablePlatformAPIFallbacks)
            ?? defaults.enablePlatformAPIFallbacks
        maxImagesPerPost = try values.decodeIfPresent(Int.self, forKey: .maxImagesPerPost)
            ?? defaults.maxImagesPerPost
        let sortName = try values.decodeIfPresent(String.self, forKey: .sortMode)
        let mode = sortName.flatMap(SortMode.init(rawValue:)) ?? defaults.sortMode
        sortMode = SortMode.browseModes.contains(mode) ? mode : defaults.sortMode
    }
}

/// Coordinates EncryptedVault (E2EE iCloud Drive storage), SearchIndex (local FTS5),
/// PostExtractor (link/post/@username/media capture), and decrypted media previews.
@MainActor
public final class ClipStore: ObservableObject {
    @Published public private(set) var clips: [Clip] = []
    @Published public private(set) var vaultStatus: VaultStatus?
    @Published public private(set) var isUnlocked: Bool = false
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var isPreviewLoading: Bool = false
    @Published public private(set) var activePreview: LivePostPreview?
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var lastError: String?

    @Published public var searchQuery: String = ""
    @Published public var selectedFilter: ClipFilter = .all
    @Published public var preferences: AppPreferences
    public var sortMode: SortMode {
        searchQuery.contains(where: { !$0.isWhitespace }) ? .relevance : preferences.sortMode
    }

    private var vault: EncryptedVault?
    private let searchIndex: SearchIndex
    private let extractor: PostExtractor
    private let keyStore: KeyStoreProtocol?
    private let appSupportDirectory: URL
    private let mediaCache = NSCache<NSString, NSImage>()
    private let mediaBytesCache = NSCache<NSString, NSData>()
    private let preferencesURL: URL
    private let tempMediaDirectory: URL
    private var previewTask: Task<Void, Never>?
    private var activePreviewInputURL: URL?
    private var searchRevision = 0

    public init(
        vaultURL: URL? = nil,
        indexDatabaseURL: URL? = nil,
        appSupportDirectory: URL? = nil,
        keyStore: KeyStoreProtocol? = nil,
        httpClient: HTTPClient = URLSessionHTTPClient()
    ) throws {
        let appDir: URL
        if let appSupportDirectory {
            appDir = appSupportDirectory
        } else if let indexDatabaseURL {
            appDir = indexDatabaseURL.deletingLastPathComponent()
        } else {
            appDir = EncryptedVault.appSupportDirectory()
        }
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)

        self.preferencesURL = appDir.appendingPathComponent("preferences.json")
        self.preferences = Self.loadPreferences(from: preferencesURL)
        self.keyStore = keyStore
        self.appSupportDirectory = appDir
        self.extractor = PostExtractor(http: httpClient)
        self.searchIndex = try SearchIndex(databaseURL: indexDatabaseURL ?? appDir.appendingPathComponent("index.sqlite"))
        self.tempMediaDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypins-media-\(UUID().uuidString)", isDirectory: true)
        self.mediaCache.countLimit = 250
        self.mediaBytesCache.countLimit = 100
        self.mediaBytesCache.totalCostLimit = 128 * 1024 * 1024

        if let vaultURL {
            try openVault(at: vaultURL)
        } else if let path = preferences.customVaultPath {
            try openVault(at: URL(fileURLWithPath: path, isDirectory: true))
        } else if preferences.useICloudDrive {
            do {
                try openVault(at: nil, locationKind: .iCloudDrive)
            } catch EncryptedVaultError.iCloudDriveUnavailable {
                try openVault(at: nil, persistLocation: false)
            }
        } else {
            try openVault(at: nil)
        }
    }

    public func openVault(at customURL: URL?, locationKind: VaultLocationKind? = nil) throws {
        try openVault(at: customURL, locationKind: locationKind, persistLocation: true)
    }

    private func openVault(at customURL: URL?, locationKind: VaultLocationKind? = nil, persistLocation: Bool) throws {
        let kind = locationKind ?? (customURL == nil ? .localFallback : .customFolder)
        let url: URL
        if let customURL {
            url = customURL
        } else if kind == .iCloudDrive {
            url = try EncryptedVault.iCloudDriveVaultURL()
        } else {
            url = appSupportDirectory.appendingPathComponent("Vault", isDirectory: true)
        }
        let keyDirectory = appSupportDirectory.appendingPathComponent("Vault Keys", isDirectory: true)
        let vaultPath = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let keyPath = keyDirectory.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard !keyPath.starts(with: vaultPath), !vaultPath.starts(with: keyPath) else {
            throw EncryptedVaultError.vaultContainsKeyDirectory
        }
        let newVault = try EncryptedVault(
            vaultURL: url,
            locationKind: kind,
            keyStore: keyStore ?? LocalVaultKeyStore(directory: keyDirectory, vaultURL: url)
        )
        self.vault = newVault
        searchRevision += 1
        isUnlocked = false
        clips = []
        vaultStatus = nil
        lastError = nil
        mediaCache.removeAllObjects()
        mediaBytesCache.removeAllObjects()

        if persistLocation {
            preferences.customVaultPath = kind == .customFolder ? url.path : nil
            preferences.useICloudDrive = kind == .iCloudDrive
            savePreferences()
        }

        Task {
            await refreshStateFromVault()
        }
    }

    public func refreshStateFromVault() async {
        guard let vault else { return }
        let unlocked = await vault.isUnlocked
        guard self.vault === vault else { return }
        if unlocked {
            do {
                let allClips = try await vault.loadAllClips()
                guard self.vault === vault else { return }
                try await searchIndex.replaceAll(with: allClips)
                guard self.vault === vault else { return }
                self.isUnlocked = true
                try await reloadSearchResults()
                let status = await vault.status(clipCount: allClips.count, lastSyncedAt: Date())
                guard self.vault === vault else { return }
                self.vaultStatus = status
                self.lastError = nil
            } catch {
                self.lastError = error.localizedDescription
            }
        } else {
            self.isUnlocked = false
            self.clips = []
            let status = await vault.status(clipCount: 0, lastSyncedAt: nil)
            guard self.vault === vault else { return }
            self.vaultStatus = status
        }
    }

    public func reloadSearchResults() async throws {
        searchRevision += 1
        let revision = searchRevision
        let results = try await searchIndex.search(
            query: searchQuery,
            filter: selectedFilter,
            sort: sortMode
        )
        if revision == searchRevision {
            clips = results
        }
    }

    public func setSortMode(_ mode: SortMode) {
        guard SortMode.browseModes.contains(mode), preferences.sortMode != mode else { return }
        preferences.sortMode = mode
        savePreferences()
        Task {
            do {
                try await reloadSearchResults()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    /// The complete unlocked vault, independent of the active search and filter.
    public func basicClipsArchive() async throws -> (vault: EncryptedVault, clips: [Clip], downloadsPending: Bool)? {
        guard let vault, await vault.isUnlocked, self.vault === vault else { return nil }
        let snapshot = try await vault.scanClips()
        guard self.vault === vault else { return nil }
        return (vault, snapshot.clips, snapshot.downloadsPending)
    }

    public func loadPreview(for rawURL: String) {
        clearPreview()
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let inputURL = PostExtractor.normalizeInputURL(trimmed) else { return }

        activePreviewInputURL = inputURL
        isPreviewLoading = true
        lastError = nil
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let options = ExtractionOptions(
                    maxImagesPerPost: preferences.maxImagesPerPost,
                    enablePlatformAPIFallbacks: preferences.enablePlatformAPIFallbacks
                )
                let draft = try await extractor.extractPost(from: trimmed, options: options)
                guard !Task.isCancelled else { return }
                let media = await extractor.downloadPreviewMedia(candidates: draft.mediaCandidates, options: options)
                guard !Task.isCancelled else { return }
                self.activePreview = LivePostPreview(draft: draft, media: media)
                self.isPreviewLoading = false
            } catch {
                if !Task.isCancelled {
                    self.activePreview = nil
                    self.isPreviewLoading = false
                }
            }
        }
    }

    public func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        activePreviewInputURL = nil
        activePreview = nil
        isPreviewLoading = false
    }

    public func savePost(
        rawURL: String,
        manualHandle: String? = nil,
        tags: [String] = [],
        notes: String = "",
        attachedImageData: Data? = nil,
        attachedImageMime: String = "image/png",
        attachedFile: PinAttachment? = nil
    ) async -> Clip? {
        guard !isBusy, let vault else { return nil }
        isBusy = true
        lastError = nil
        statusMessage = "Extracting post, @username & media…"
        defer {
            isBusy = false
            statusMessage = nil
        }

        do {
            let attachment = attachedFile ?? attachedImageData.flatMap { bytes in
                bytes.isEmpty ? nil : PinAttachment(data: bytes, mimeType: attachedImageMime)
            }
            let options = ExtractionOptions(
                maxImagesPerPost: preferences.maxImagesPerPost,
                enablePlatformAPIFallbacks: preferences.enablePlatformAPIFallbacks
            )

            let normalizedInput = PostExtractor.normalizeInputURL(rawURL)
            if isPreviewLoading { clearPreview() }
            let draft: ExtractedPostDraft
            var archivedMedia: [ArchivedMedia] = []

            if let attachment, rawURL == Clip.clipboardImageURL || rawURL == Clip.clipboardFileURL {
                draft = ExtractedPostDraft(
                    url: rawURL, title: attachment.filename ?? "Pasted Image", postText: "",
                    rawExtractedText: "", uploaderHandle: nil, uploaderDisplayName: nil,
                    platform: rawURL == Clip.clipboardFileURL ? "file" : "clipboard",
                    publishedAt: nil, mediaCandidates: [], archiveStatus: .complete
                )
                statusMessage = "Encrypting attachment…"
            } else if let preview = activePreview,
               let normalizedInput,
               normalizedInput == activePreviewInputURL || normalizedInput.absoluteString == preview.draft.url {
                draft = preview.draft
                statusMessage = "Encrypting media & post to vault…"
                for item in preview.media {
                    if let stored = try? await vault.storeMedia(
                        data: item.data,
                        originalURL: item.originalURL,
                        mimeType: item.mimeType,
                        kind: item.kind,
                        altText: item.altText
                    ) {
                        archivedMedia.append(stored)
                    }
                }
            } else {
                draft = try await extractor.extractPost(from: rawURL, options: options)
                statusMessage = "Encrypting media & post to vault…"
                archivedMedia = await extractor.downloadAndEncryptMedia(
                    candidates: draft.mediaCandidates,
                    into: vault,
                    options: options
                )
            }

            if let attachment {
                let pasted = try await vault.storeMedia(
                    data: attachment.data,
                    originalURL: attachment.kind == .image ? Clip.pastedImageSource : Clip.attachmentFileSource,
                    mimeType: attachment.mimeType,
                    kind: attachment.kind,
                    altText: attachment.kind == .image ? "Attached image" : nil,
                    originalFilename: attachment.filename
                )
                archivedMedia.insert(pasted, at: 0)
            }

            let chosenHandle = Clip.normalizeHandle(manualHandle) ?? draft.uploaderHandle
            let clip = Clip(
                url: draft.url,
                title: draft.title,
                postText: draft.postText,
                rawExtractedText: draft.rawExtractedText,
                uploaderHandle: chosenHandle,
                uploaderDisplayName: draft.uploaderDisplayName,
                platform: draft.platform,
                publishedAt: draft.publishedAt,
                media: archivedMedia,
                tags: tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                notes: notes,
                archiveStatus: (!archivedMedia.isEmpty || draft.archiveStatus == .complete) ? .complete : draft.archiveStatus,
                usedStructuredExtraction: draft.usedStructuredExtraction
            )

            try await vault.saveClip(clip)
            try await searchIndex.upsert(clip)
            try await reloadSearchResults()
            let total = try await searchIndex.search(query: "", filter: .all, limit: 10_000, sort: .newest).count
            self.vaultStatus = await vault.status(clipCount: total, lastSyncedAt: Date())
            clearPreview()
            return clip
        } catch {
            self.lastError = error.localizedDescription
            return nil
        }
    }

    public func updateClip(_ clip: Clip) async {
        guard let vault else { return }
        var updated = clip
        updated.updatedAt = Date()
        updated.uploaderHandle = Clip.normalizeHandle(clip.uploaderHandle)
        do {
            try await vault.saveClip(updated)
            try await searchIndex.upsert(updated)
            try await reloadSearchResults()
            self.lastError = nil
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func toggleFavorite(_ clip: Clip) async {
        var copy = clip
        copy.isFavorite.toggle()
        await updateClip(copy)
    }

    public func toggleArchived(_ clip: Clip) async {
        var copy = clip
        copy.isArchived.toggle()
        await updateClip(copy)
    }

    public func deleteClip(_ clip: Clip) async {
        guard let vault else { return }
        do {
            try await vault.deleteClip(clip)
            try await searchIndex.delete(id: clip.id)
            try await reloadSearchResults()
            self.vaultStatus = await vault.status(clipCount: clips.count, lastSyncedAt: Date())
            self.lastError = nil
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func loadDecryptedImage(for media: ArchivedMedia) async -> NSImage? {
        if let cached = mediaCache.object(forKey: media.sha256 as NSString) {
            return cached
        }
        do {
            let data = try await loadDecryptedMediaBytes(for: media)
            if let image = NSImage(data: data) {
                mediaCache.setObject(image, forKey: media.sha256 as NSString)
                return image
            }
        } catch {
            self.lastError = error.localizedDescription
        }
        return nil
    }

    public func loadDecryptedMediaBytes(for media: ArchivedMedia) async throws -> Data {
        if let cached = mediaBytesCache.object(forKey: media.sha256 as NSString) {
            return Data(referencing: cached)
        }
        guard let vault else { throw EncryptedVaultError.vaultLocked }
        let data = try await vault.loadMediaData(for: media)
        guard self.vault === vault else { throw EncryptedVaultError.vaultLocked }
        mediaBytesCache.setObject(data as NSData, forKey: media.sha256 as NSString, cost: data.count)
        return data
    }

    public func decryptedMediaTempURL(for media: ArchivedMedia) async -> URL? {
        guard let data = try? await loadDecryptedMediaBytes(for: media) else { return nil }
        return tempMediaURL(for: data, mimeType: media.mimeType, cacheKey: media.sha256, filename: media.filename)
    }

    public func tempMediaURL(for data: Data, mimeType: String, cacheKey: String, filename: String? = nil) -> URL? {
        guard !cacheKey.isEmpty, cacheKey.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return nil
        }
        let directory: URL
        let target: URL
        if let filename, !filename.isEmpty, filename != ".", filename != "..",
           !filename.contains("/"), !filename.contains("\\") {
            directory = tempMediaDirectory.appendingPathComponent(cacheKey, isDirectory: true)
            target = directory.appendingPathComponent(filename)
        } else {
            directory = tempMediaDirectory
            target = directory.appendingPathComponent("\(cacheKey).\(Self.fileExtension(for: mimeType))")
        }
        do {
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            if !FileManager.default.fileExists(atPath: target.path) {
                try data.write(to: target, options: .atomic)
            }
            return target
        } catch {
            return nil
        }
    }

    public func cleanupTempMediaFiles() {
        try? FileManager.default.removeItem(at: tempMediaDirectory)
    }

    private static func fileExtension(for mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "video/x-matroska": return "mkv"
        case "image/gif": return "gif"
        case "image/jpeg": return "jpg"
        case "image/webp": return "webp"
        case "application/x-webloc": return "webloc"
        default: return UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "png"
        }
    }

    public func setSyncPassphrase(_ passphrase: String) async -> Bool {
        guard let vault else { return false }
        do {
            try await vault.configureSyncPassphrase(passphrase)
            self.vaultStatus = await vault.status(clipCount: clips.count, lastSyncedAt: Date())
            self.lastError = nil
            return true
        } catch {
            self.lastError = error.localizedDescription
            return false
        }
    }

    public func unlockWithSyncPassphrase(_ passphrase: String) async -> Bool {
        guard let vault else { return false }
        do {
            try await vault.unlockWithSyncPassphrase(passphrase)
            await refreshStateFromVault()
            return true
        } catch {
            self.lastError = error.localizedDescription
            return false
        }
    }

    public func unlockWithRecoveryKey(_ keyBase64: String) async -> Bool {
        guard let vault else { return false }
        do {
            try await vault.unlockWithRecoveryKey(keyBase64)
            await refreshStateFromVault()
            return true
        } catch {
            self.lastError = error.localizedDescription
            return false
        }
    }

    public func restoreFromLegacyKeychain() async {
        guard let vault else { return }
        do {
            try await vault.restoreFromLegacyKeychain()
            guard self.vault === vault else { return }
            await refreshStateFromVault()
        } catch {
            guard self.vault === vault else { return }
            self.lastError = error.localizedDescription
        }
    }

    public func exportRecoveryKey() async -> String? {
        guard let vault else { return nil }
        return try? await vault.currentRecoveryKeyBase64()
    }

    public func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) {
            try? data.write(to: preferencesURL, options: .atomic)
        }
    }

    private static func loadPreferences(from url: URL) -> AppPreferences {
        guard let data = try? Data(contentsOf: url),
              let prefs = try? JSONDecoder().decode(AppPreferences.self, from: data) else {
            return AppPreferences()
        }
        return prefs
    }
}
