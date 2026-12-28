// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import AVFoundation
#else
import UIKit
#endif

public struct AppPreferences: Codable, Sendable {
    public var customVaultPath: String?
    public var useICloudDrive: Bool
    var pendingInitialCloudSetup: Bool?
    public var enablePlatformAPIFallbacks: Bool
    public var maxImagesPerPost: Int
    public var sortMode: SortMode

    private enum CodingKeys: String, CodingKey {
        case customVaultPath, useICloudDrive, pendingInitialCloudSetup, enablePlatformAPIFallbacks, maxImagesPerPost, sortMode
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
        pendingInitialCloudSetup = try values.decodeIfPresent(Bool.self, forKey: .pendingInitialCloudSetup)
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
    let snapshots = SnapshotQueue()
    let previewPlayback = PreviewPlayback()
    @Published private(set) var searches: [String:String] = [:]
    @Published public private(set) var recentSearches: [String] = []

    private func searchHistoryURL(for vault: EncryptedVault) -> URL {
        let path = vault.vaultURL.standardizedFileURL.path
        let name = VaultCrypto.sha256Hex(Data(path.utf8)) + ".enc"
        return appSupportDirectory.appendingPathComponent("Search History", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func galleryOrderURL(for vault: EncryptedVault) -> URL {
        let path = vault.vaultURL.standardizedFileURL.path
        let name = VaultCrypto.sha256Hex(Data(path.utf8)) + ".enc"
        return appSupportDirectory.appendingPathComponent("Gallery Order", isDirectory: true)
            .appendingPathComponent(name)
    }

    public func recordSearch(_ query: String) async {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await updateRecentSearches(query)
    }

    public func clearRecentSearches() async { await updateRecentSearches(nil) }

    private func updateRecentSearches(_ query: String?) async {
        guard let vault, isUnlocked else { return }
        do {
            let history = try await vault.updateSearchHistory(query, at: searchHistoryURL(for: vault))
            if self.vault === vault, isUnlocked { recentSearches = history }
        } catch {
            if self.vault === vault, isUnlocked { lastError = error.localizedDescription }
        }
    }

    func saveSearch(_ name: String, query: String?) async {
        guard let vault, isUnlocked else { return }
        do {
            let result = try await vault.updateSearch(name, query: query)
            if self.vault === vault, isUnlocked { searches = result }
        } catch { lastError = error.localizedDescription }
    }

    #if os(macOS)
    public let assistant = LiveAssistant()
    #endif
    @Published private(set) var history = LibraryHistory()
    private var editingBatch = false

    public var undoTitle: String? { history.undo.last?.title }
    public var redoTitle: String? { history.redo.last?.title }

    public func replayHistory(redo: Bool) async {
        guard isUnlocked, let vault, !isBusy, !editingBatch,
              let edit = redo ? history.redo.last : history.undo.last else { return }
        if let search = edit.search {
            history.finish(redoing: redo)
            searchQuery = redo ? search.after : search.before
            try? await reloadSearchResults()
            return
        }
        isBusy = true
        vaultRevision += 1
        defer { isBusy = false }
        do {
            if edit.folders != nil { try await drainBoard(vault) }
            let pins = try await vault.replay(edit, redo: redo)
            guard self.vault === vault, isUnlocked else { return }
            if (redo ? history.redo.last : history.undo.last)?.id == edit.id { history.finish(redoing: redo) }
            for pin in pins {
                guard self.vault === vault else { return }
                try await searchIndex.upsert(pin)
            }
            try await reloadLibrary(for: vault)
            if edit.layouts != nil { await refreshBoard(vault, ids: []) }
            lastError = nil
        } catch PinEdit.Conflict.changed {
            guard self.vault === vault else { return }
            if (redo ? history.redo.last : history.undo.last)?.id == edit.id { history.discard(redoing: redo) }
            lastError = "Skipped this change because the same fields were edited elsewhere."
        } catch { lastError = error.localizedDescription }
    }

    @Published public var selection: Set<UUID> = []
    @Published public var selecting = false {
        didSet { if !selecting { selection.removeAll() } }
    }
    @Published public private(set) var clips: [Clip] = []
    @Published public private(set) var isShuffled = false
    private var originalOrder = [UUID]()

    static func preservingOrder(_ incoming: [Clip], ids: [UUID]) -> [Clip] {
        var remains = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var ordered = ids.compactMap { remains.removeValue(forKey: $0) }
        for pin in incoming where remains.removeValue(forKey: pin.id) != nil { ordered.append(pin) }
        return ordered
    }

    public func shuffleView() {
        guard clips.count > 1 else { return }
        if !isShuffled { originalOrder = clips.map(\.id); isShuffled = true }
        var next = clips.shuffled()
        if next.first?.id == clips.first?.id { next.swapAt(0, Int.random(in: 1..<next.count)) }
        clips = next
    }

    public func resetShuffle() {
        guard isShuffled else { return }
        clips = Self.preservingOrder(clips, ids: originalOrder)
        originalOrder = []
        isShuffled = false
    }
    @Published public private(set) var board = PinBoard()
    private var libraryBoard = PinBoard() {
        didSet { projectBoard() }
    }
    // Match the displayed search results, not a pending sidebar selection.
    public var canvasCollection: String? {
        galleryScope.folders.count == 1 ? galleryScope.folders.first : nil
    }
    private func projectBoard() {
        let projected = libraryBoard.projected(into: canvasCollection)
        if board != projected { board = projected }
    }
    @Published public private(set) var boardError: String?
    @Published public private(set) var ink: [InkStroke] = []
    @Published public private(set) var inkError: String?
    private var inkQueue: [InkEdit] = []
    private var inkRevision = 0
    private var writingInk = false
    private var boardRevision = 0
    private var pendingBoardChanges: [String: Set<UUID>] = [:]
    @Published public private(set) var recentClips: [Clip] = []
    @Published private(set) var sidebarCounts = SidebarCounts()
    @Published public private(set) var folders: [String] = []
    @Published public private(set) var vaultStatus: VaultStatus?
    @Published public private(set) var waitingForSavedLibrary = false
    @Published public private(set) var isUnlocked: Bool = false
    @Published public private(set) var isBusy: Bool = false
    @Published public private(set) var isPreviewLoading: Bool = false
    @Published public private(set) var activePreview: LivePostPreview?
    @Published public private(set) var statusMessage: String?
    @Published public internal(set) var lastError: String?

    @Published private(set) var similarPin: UUID?
    private var matchingTask: Task<Void, Never>?
    private var localSignatures: [String:Data] = [:]

    private func clearMatches() {
        matchingTask?.cancel()
        matchingTask = nil
        similarPin = nil
        localSignatures.removeAll()
    }

    // Older pins already have a palette and labels. Refine these matches
    // without downloading originals, writing vault records or changing Undo.
    private func refineMatches(_ seed: Clip, in source: EncryptedVault) async {
        let snapshot = clips
        var updated = false
        for pin in [seed] + snapshot where pin.visual != nil && pin.visual?.imageSignature == nil {
            guard !Task.isCancelled, similarPin == seed.id, vault === source, isUnlocked else { return }
            guard let item = pin.media.first(where: { $0.kind == .image }),
                  item.byteSize < 32_000_000, localSignatures[item.sha256] == nil,
                  localSignatures.count < 8192, let data = try? await source.residentMedia(item),
                  let signature = await ImageSignature.describe(data) else { continue }
            guard !Task.isCancelled, similarPin == seed.id, vault === source, isUnlocked else { return }
            localSignatures[item.sha256] = signature
            updated = true
        }
        if updated, !Task.isCancelled, similarPin == seed.id, vault === source, isUnlocked {
            try? await reloadSearchResults()
        }
    }

    public func rankSimilar(to pin: Clip?) {
        resetShuffle()
        matchingTask?.cancel()
        similarPin = pin?.id
        matchingTask = Task(priority: .utility) {
            try? await reloadSearchResults()
            if let pin, let vault { await refineMatches(pin, in: vault) }
        }
    }
    @Published private(set) var stackPath: [String] = []
    @Published private(set) var stackChildren: [StackGroup] = []
    func openLibraryFilter(_ filter: ClipFilter) {
        guard isUnlocked else { return }
        selectedFolder = nil
        selectedFilter = filter
        searchQuery = ""
        similarPin = nil
        showStack([])
    }

    func showStack(_ path: [String]) {
        selection.removeAll()
        stackPath = path
        Task { try? await reloadSearchResults() }
    }

    @Published public var searchQuery: String = ""
    @Published public private(set) var collectionReveal: UUID?
    private var pendingReveal: (id: UUID, folder: String)?

    public func showInCollection(_ clip: Clip) async {
        guard isUnlocked, !clip.isArchived, clip.trashedAt == nil,
              let folder = clip.paths.first else { return }
        collectionReveal = nil
        selecting = false
        searchQuery = ""
        resetShuffle()
        similarPin = nil
        selectedFilter = .all
        selectedFolder = folder
        stackPath = clip.stackPath ?? []
        pendingReveal = (clip.id, folder)
        try? await reloadSearchResults()
    }

    public func didRevealInCollection(_ id: UUID) {
        if collectionReveal == id { collectionReveal = nil }
    }

    public func clearSearch() {
        guard isUnlocked, !searchQuery.isEmpty else { return }
        let transition = (before: searchQuery, after: "")
        history.record(LibraryEdit(title: AppLanguage.text("Clear Search"), pins: [], search: transition))
        searchQuery = ""
        Task { try? await reloadSearchResults() }
    }

    @Published public var selectedFilter: ClipFilter = .all
    @Published private(set) var tagFolders = TagFolders()
    @Published public var showsSidebar = false
    @Published var folderSelection = Set<String>()
    @Published public var selectedFolder: String? {
        didSet { folderSelection = Set([selectedFolder].compactMap { $0 }) }
    }
    @Published private(set) var appearance = UserDefaults.standard
    @Published public var preferences: AppPreferences
    public var sortMode: SortMode {
        LibraryQuery(searchQuery).text.isEmpty ? preferences.sortMode : .relevance
    }

    private var vault: EncryptedVault?
    private let searchIndex: SearchIndex
    private let extractor: PostExtractor
    private let keyStore: KeyStoreProtocol?
    private let automaticallyRecoverLegacyKeys: Bool
    private let protectNewVaultKeysWithTouchID: Bool
    private let openExistingVault: Bool
    private let useSecurityScopedVault: Bool
    private let grantedFolder: URL?
    private let searchResultLimit: Int
    private let appSupportDirectory: URL
    #if os(macOS)
    private let mediaCache = NSCache<NSString, NSImage>()
    #endif
    let thumbnailCache = NSCache<NSString, CGImage>()
    func evictThumbnail(_ media: ArchivedMedia) {
        thumbnailCache.removeObject(forKey: media.thumbnailID as NSString)
        thumbnailCache.removeObject(forKey: (media.thumbnailID + ".developed") as NSString)
    }
    let thumbnailRefresh = PassthroughSubject<UUID,Never>()
    public func refreshThumbnail(_ pin: Clip) {
        for media in pin.media { evictThumbnail(media) }
        thumbnailRefresh.send(pin.id)
    }
    private let mediaBytesCache = NSCache<NSString, NSData>()
    private let preferencesURL: URL
    private let tempMediaDirectory: URL
    private var previewTask: Task<Void, Never>?
    private var activePreviewInputURL: URL?
    private var searchRevision = 0
    private var searchTiming = SearchTiming()
    var feedbackDiagnostics: String {
        searchTiming.report(activePins: sidebarCounts.filters[.all, default: 0])
    }
    private(set) var galleryScope = GalleryScope() {
        didSet {
            if oldValue.folders != galleryScope.folders { projectBoard() }
        }
    }
    let galleryMemory = GalleryMemory()
    private var galleryOrders = [GalleryOrder.Scope: [UUID]]()
    private var reorderingGallery = false
    private var vaultRevision = 0
    private var pendingArchives = 0

    public init(
        vaultURL: URL? = nil,
        indexDatabaseURL: URL? = nil,
        appSupportDirectory: URL? = nil,
        keyStore: KeyStoreProtocol? = nil,
        httpClient: HTTPClient = URLSessionHTTPClient(),
        automaticallyRecoverLegacyKeys: Bool = false,
        protectNewVaultKeysWithTouchID: Bool = false,
        openExistingVault: Bool = false,
        useSecurityScopedVault: Bool = false,
        grantedFolder: URL? = nil,
        preferCloudOnFirstLaunch: Bool = false,
        waitForSavedLibrary: Bool = false,
        keepIndexInMemory: Bool = false,
        searchResultLimit: Int = 200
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
        self.automaticallyRecoverLegacyKeys = automaticallyRecoverLegacyKeys
        self.protectNewVaultKeysWithTouchID = protectNewVaultKeysWithTouchID
        self.openExistingVault = openExistingVault
        self.useSecurityScopedVault = useSecurityScopedVault
        self.grantedFolder = grantedFolder
        self.searchResultLimit = searchResultLimit
        self.appSupportDirectory = appDir
        self.extractor = PostExtractor(http: httpClient)
        self.searchIndex = try SearchIndex(
            databaseURL: indexDatabaseURL ?? appDir.appendingPathComponent("index.sqlite"),
            inMemory: protectNewVaultKeysWithTouchID || keepIndexInMemory
        )
        self.tempMediaDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypins-media-\(UUID().uuidString)", isDirectory: true)
        #if os(macOS)
        self.mediaCache.countLimit = 250
        #endif
        thumbnailCache.totalCostLimit = 48 * 1024 * 1024
        self.mediaBytesCache.countLimit = 100
        self.mediaBytesCache.totalCostLimit = 128 * 1024 * 1024

        if let vaultURL {
            try openVault(at: vaultURL, locationKind: useSecurityScopedVault ? .iCloudDrive : nil)
        } else if waitForSavedLibrary, preferences.customVaultPath != nil || preferences.useICloudDrive {
            waitingForSavedLibrary = true
            retrySavedLibrary()
        } else if let path = preferences.customVaultPath {
            try openVault(at: URL(fileURLWithPath: path, isDirectory: true))
        } else if preferences.pendingInitialCloudSetup == true {
            try openVault(at: nil, persistLocation: false)
        } else if preferences.useICloudDrive || (preferCloudOnFirstLaunch
                    && !FileManager.default.fileExists(atPath: preferencesURL.path)
                    && !FileManager.default.fileExists(atPath: appDir.appendingPathComponent("Vault").path)) {
            do {
                try openVault(at: nil, locationKind: .iCloudDrive)
            } catch EncryptedVaultError.iCloudDriveUnavailable {
                let firstLaunch = !preferences.useICloudDrive
                try openVault(at: nil, persistLocation: false)
                if firstLaunch {
                    preferences.pendingInitialCloudSetup = true
                    savePreferences()
                }
            }
        } else {
            try openVault(at: nil)
        }
    }

    public func openVault(at customURL: URL?, locationKind: VaultLocationKind? = nil) throws {
        try openVault(at: customURL, locationKind: locationKind, persistLocation: true)
    }

    public func retrySavedLibrary() {
        guard waitingForSavedLibrary else { return }
        do {
            if let path = preferences.customVaultPath {
                try openVault(at: URL(fileURLWithPath: path, isDirectory: true), existingOnly: true)
            } else {
                try openVault(at: nil, locationKind: .iCloudDrive, existingOnly: true)
            }
        } catch EncryptedVaultError.missingVault {
            lastError = nil
        } catch EncryptedVaultError.iCloudDriveUnavailable {
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func openVault(at customURL: URL?, locationKind: VaultLocationKind? = nil,
                           persistLocation: Bool = true, existingOnly: Bool = false) throws {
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
        if existingOnly {
            let records = url.appendingPathComponent("clips", isDirectory: true)
            guard (try? records.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw EncryptedVaultError.missingVault
            }
        }
        let newVault = try EncryptedVault(
            vaultURL: url,
            locationKind: kind,
            keyStore: keyStore ?? LocalVaultKeyStore(directory: keyDirectory, vaultURL: url),
            protectNewKeyWithTouchID: protectNewVaultKeysWithTouchID,
            openExisting: openExistingVault || existingOnly,
            useSecurityScope: useSecurityScopedVault, grantedFolder: grantedFolder
        )
        self.vault = newVault
        waitingForSavedLibrary = false
        snapshots.reset()
        appearance = LibraryAppearance.open(url, sort: preferences.sortMode)
        #if os(iOS)
        appearance.register(defaults: ["galleryGap": 4.0, "galleryCaptions": false])
        #endif
        if let value = appearance.string(forKey: "browseSort"), let mode = SortMode(rawValue: value),
           SortMode.browseModes.contains(mode) {
            preferences.sortMode = mode
        }
        libraryBoard = PinBoard()
        noCameraDate.removeAll()
        pendingBoardChanges.removeAll()
        inkRevision += 1
        inkQueue.removeAll()
        writingInk = false
        ink = []
        inkError = nil
        boardError = nil
        boardRevision += 1
        searchRevision += 1
        searchTiming = SearchTiming()
        #if os(macOS)
        assistant.stop()
        #endif
        snapshots.reset()
        previewPlayback.clear()
        isUnlocked = false
        selecting = false
        clips = []
        clearMatches()
        retryTask?.cancel()
        retryTask = nil
        originalOrder = []; isShuffled = false
        sidebarCounts = SidebarCounts()
        stackPath = []; stackChildren = []; similarPin = nil
        recentClips = []
        folders = []
        searches = [:]
        recentSearches = []
        galleryOrders.removeAll()
        searchQuery = ""
        selectedFolder = nil
        history = LibraryHistory()
        tagFolders = TagFolders()
        galleryMemory.clear()
        pendingReveal = nil
        collectionReveal = nil
        vaultStatus = nil
        lastError = nil
        #if os(macOS)
        mediaCache.removeAllObjects()
        #endif
        thumbnailCache.removeAllObjects()
        mediaBytesCache.removeAllObjects()

        if persistLocation {
            preferences.pendingInitialCloudSetup = nil
            preferences.customVaultPath = kind == .customFolder ? url.path : nil
            preferences.useICloudDrive = kind == .iCloudDrive
            savePreferences()
        }

        Task {
            await refreshStateFromVault()
        }
    }

    private var cachingFiles = false
    public func cacheOfflineFiles() {
        guard !cachingFiles, let vault, isUnlocked, vault.locationKind == .iCloudDrive else { return }
        cachingFiles = true
        Task {
            defer { cachingFiles = false }
            _ = try? await vault.keepDownloaded()
        }
    }

    public func refreshStateFromVault() async { await refreshStateFromVault(rebuild: false) }

    func refreshStateFromVault(rebuild: Bool) async {
        guard let vault, !isBusy else { return }
        let revision = vaultRevision
        #if os(macOS)
        var unlocked = await vault.isUnlocked
        if !unlocked, automaticallyRecoverLegacyKeys {
            unlocked = (try? await vault.restoreLegacyKey(allowingInteraction: false)) == true
        }
        #else
        let unlocked = await vault.isUnlocked
        #endif
        guard self.vault === vault, revision == vaultRevision else { return }
        if unlocked {
            do {
                let allClips = try await vault.loadAllClips()
                guard self.vault === vault, revision == vaultRevision else { return }
                try await searchIndex.replaceAll(with: allClips, rebuild: rebuild)
                guard self.vault === vault, revision == vaultRevision else { return }
                if !self.isUnlocked {
                    let history = try? await vault.searchHistory(at: searchHistoryURL(for: vault))
                    let orders = try? await vault.galleryOrders(at: galleryOrderURL(for: vault))
                    guard self.vault === vault, revision == vaultRevision else { return }
                    if !self.isUnlocked {
                        recentSearches = history ?? []
                        galleryOrders = Dictionary((orders ?? []).map { ($0.scope, $0.ids) }, uniquingKeysWith: { _, last in last })
                    }
                }
                self.isUnlocked = true
                try await reloadLibrary(for: vault)
                guard self.vault === vault, revision == vaultRevision else { return }
                self.lastError = nil
                await refreshBoard(vault, ids: allClips.map(\.id))
                await refreshInk(vault)
                if self.vault === vault {
                    scheduleRetries()
                    indexResidentImages(allClips, in: vault)
                }
            } catch {
                if self.vault === vault, revision == vaultRevision { self.lastError = error.localizedDescription }
            }
        } else {
            thumbnailCache.removeAllObjects()
            #if os(macOS)
            assistant.stop()
            #endif
            self.snapshots.reset()
            self.previewPlayback.clear()
            self.isUnlocked = false
            noCameraDate.removeAll()
            searchRevision += 1
            searchTiming = SearchTiming()
            try? await searchIndex.replaceAll(with: [])
            guard self.vault === vault, revision == vaultRevision, !self.isUnlocked else { return }
            self.selecting = false
            history = LibraryHistory()
            tagFolders = TagFolders()
            galleryMemory.clear()
            pendingReveal = nil
            collectionReveal = nil
            self.clips = []
            clearMatches()
            retryTask?.cancel()
            retryTask = nil
            originalOrder = []; isShuffled = false
            self.stackPath = []; self.stackChildren = []; self.similarPin = nil
            self.recentClips = []
            self.folders = []
            self.searches = [:]
            self.recentSearches = []
            galleryOrders.removeAll()
            self.searchQuery = ""
            self.selectedFolder = nil
            let status = await vault.status(clipCount: 0, lastSyncedAt: nil)
            guard self.vault === vault else { return }
            self.vaultStatus = status
        }
    }

    private var indexingImages = false
    private var skippedImages = Set<String>()
    private var checkedDurations = Set<UUID>()
    private var noCameraDate = Set<String>()

    private func needsPhotoDate(_ pin: Clip) -> Bool {
        guard pin.trashedAt == nil, let visual = pin.visual, visual.capturedAt == nil,
              let media = pin.media.first(where: { $0.kind == .image }) else { return false }
        return (1...32_000_000).contains(media.byteSize) && !noCameraDate.contains(media.sha256)
    }

    func backfillPhotoDates(_ pins: [Clip]) async throws {
        guard isUnlocked, let source = vault else { return }
        var changed = false
        for pin in pins where needsPhotoDate(pin) {
            guard vault === source, isUnlocked, !isBusy, !editingBatch, !Task.isCancelled else { break }
            guard let media = pin.media.first(where: { $0.kind == .image }),
                  let bytes = try? await source.residentMedia(media) else { continue }
            let captured = await Task.detached(priority: .utility) { PinAttachment.photoDate(bytes) }.value
            guard vault === source, isUnlocked, !isBusy, !editingBatch, !Task.isCancelled else { break }
            guard let captured else {
                noCameraDate.insert(media.sha256)
                continue
            }
            do {
                vaultRevision += 1
                guard let saved = try await source.editClip(id: pin.id, { latest in
                    guard latest.trashedAt == nil, latest.visual?.capturedAt == nil, latest.visual != nil,
                          latest.media.first(where: { $0.kind == .image })?.sha256 == media.sha256 else {
                        throw PinEdit.Conflict.changed
                    }
                    latest.visual?.capturedAt = captured
                }), vault === source, isUnlocked else { continue }
                try await searchIndex.upsert(saved)
                changed = true
            } catch PinEdit.Conflict.changed { continue }
        }
        if changed, vault === source, isUnlocked { try await reloadLibrary(for: source) }
    }

    private func indexDurations(_ pins: [Clip], in source: EncryptedVault) async {
        for pin in pins where pin.trashedAt == nil {
            for item in pin.media where (item.kind == .video || item.kind == .audio) && item.durationSeconds == nil {
                guard self.vault === source, isUnlocked, !isBusy, !Task.isCancelled else { return }
                guard !checkedDurations.contains(item.id), item.byteSize <= 64_000_000,
                      let data = try? await source.residentMedia(item), self.vault === source, isUnlocked,
                      let url = tempMediaURL(for: data, mimeType: item.mimeType, cacheKey: item.sha256, filename: item.filename)
                    else { continue }
                checkedDurations.insert(item.id)
                guard let duration = await PinAttachment.duration(at: url), self.vault === source, isUnlocked else { continue }
                await editClip(id: pin.id) { latest in
                    if let i = latest.media.firstIndex(where: { $0.id == item.id }) {
                        latest.media[i].durationSeconds = duration
                    }
                }
            }
        }
    }

    private func indexResidentImages(_ pins: [Clip], in source: EncryptedVault) {
        guard !indexingImages, useSecurityScopedVault || automaticallyRecoverLegacyKeys else { return }
        let pending = pins.filter { $0.trashedAt == nil && $0.visual == nil && $0.media.contains(where: { $0.kind == .image }) }
        let needsDates = pins.contains(where: needsPhotoDate)
        guard !pending.isEmpty || needsDates || pins.contains(where: { pin in
            pin.media.contains { ($0.kind == .video || $0.kind == .audio) && $0.durationSeconds == nil && !checkedDurations.contains($0.id) }
        }) else { return }
        indexingImages = true
        Task(priority: .utility) {
            defer { indexingImages = false }
            await indexDurations(pins, in: source)
            if needsDates, vault === source { try? await backfillPhotoDates(pins) }
            for pin in pending {
                guard self.vault === source, isUnlocked, !isBusy, !Task.isCancelled else { return }
                guard let item = pin.media.first(where: { $0.kind == .image }),
                      !skippedImages.contains(item.sha256), item.byteSize < 32_000_000,
                      let data = try? await source.residentMedia(item) else { continue }
                guard let info = try? await VisualInfo.analyze(data) else { skippedImages.insert(item.sha256); continue }
                guard self.vault === source, isUnlocked, !isBusy, !Task.isCancelled else { return }
                await editClip(id: pin.id) { latest in
                    if latest.visual == nil, latest.media.contains(where: { $0.sha256 == item.sha256 }) { latest.visual = info }
                }
            }
        }
    }

    public func editInk(adding: [InkStroke] = [], erasing: Set<UUID> = []) {
        guard let vault, isUnlocked, !adding.isEmpty || !erasing.isEmpty else { return }
        inkRevision += 1
        ink = ink.filter { !erasing.contains($0.id) } + adding
        inkQueue.append(InkEdit(added: adding, erased: erasing))
        Task { await flushInk(vault) }
    }

    private func flushInk(_ vault: EncryptedVault) async {
        guard self.vault === vault, !writingInk else { return }
        writingInk = true
        defer { if self.vault === vault { writingInk = false } }
        do {
            while let next = inkQueue.first {
                try await vault.saveInk(next)
                guard self.vault === vault else { return }
                inkQueue.removeFirst()
            }
            inkError = nil
        } catch {
            if self.vault === vault { inkError = "Drawing waiting to sync. " + error.localizedDescription }
        }
    }

    private func refreshInk(_ vault: EncryptedVault) async {
        guard self.vault === vault else { return }
        if !inkQueue.isEmpty { await flushInk(vault) }
        guard self.vault === vault, inkQueue.isEmpty else { return }
        let revision = inkRevision
        do {
            let strokes = try await vault.loadInk()
            guard self.vault === vault, revision == inkRevision else { return }
            if ink != strokes { ink = strokes }
            inkError = nil
        } catch {
            if self.vault === vault { inkError = "Drawing unavailable. " + error.localizedDescription }
        }
    }

    private func refreshBoard(_ vault: EncryptedVault, ids: [UUID]) async {
        if !pendingBoardChanges.isEmpty {
            await flushBoard(vault, revision: boardRevision)
            guard self.vault === vault, pendingBoardChanges.isEmpty else { return }
        }
        let revision = boardRevision
        do {
            let stored = try await vault.loadBoard()
            guard self.vault === vault, revision == boardRevision else { return }
            var layout = stored ?? PinBoard()
            #if os(macOS)
            let key = "PinBoard." + VaultCrypto.sha256Hex(Data(vault.vaultURL.standardizedFileURL.path.utf8))
            if stored == nil, let data = UserDefaults.standard.data(forKey: key),
               let legacy = try? JSONDecoder().decode(PinBoard.self, from: data) {
                layout = legacy
                layout.resetViewport()
            }
            #endif
            layout.arrangeNew(ids)
            #if os(macOS)
            let additions = Set(layout.placements.keys).subtracting(stored?.placements.keys.map { $0 } ?? [])
            if !additions.isEmpty {
                layout = try await vault.saveBoard(layout, changed: additions)
            }
            #endif
            guard self.vault === vault, revision == boardRevision else { return }
            if libraryBoard != layout { libraryBoard = layout }
            boardError = nil
        } catch {
            guard self.vault === vault, revision == boardRevision else { return }
            boardError = "Waiting for the canvas. " + error.localizedDescription
        }
    }

    public struct CanvasItem: Identifiable {
        public let id: UUID
        public let pin: Clip
    }

    public var canvasItems: [CanvasItem] {
        var result = clips.map { CanvasItem(id: $0.id, pin: $0) }
        let copies = board.placements.filter { $0.value.sourcePin != nil && $0.value.removed != true }
        if !copies.isEmpty {
            let pins = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, item) in copies.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                if let source = item.sourcePin, let pin = pins[source] {
                    result.append(CanvasItem(id: id, pin: pin))
                }
            }
        }
        return result
    }

    public func isCanvasDuplicate(_ id: UUID) -> Bool {
        board.placements[id]?.sourcePin != nil
    }

    public func duplicateOnCanvas(_ id: UUID, layout: PinBoard) -> UUID? {
        guard isUnlocked,
              clips.contains(where: { $0.id == (board.placements[id]?.sourcePin ?? id) }),
              board.placements[id]?.removed != true else { return nil }
        let copy = UUID()
        var proposal = layout
        guard proposal.duplicatePlacement(id, as: copy) else { return nil }
        commitBoard(proposal, changed: [copy])
        return copy
    }

    public func removeCanvasDuplicate(_ id: UUID) {
        var proposal = board
        if proposal.removeDuplicate(id) { commitBoard(proposal, changed: [id]) }
    }

    public var hasSyncedCanvasGroups: Bool { libraryBoard.hasGroups }

    public func commitBoard(_ layout: PinBoard, changed: Set<UUID>) {
        guard let vault, isUnlocked, !changed.isEmpty else { return }
        let revision = queueBoard(layout, changed: changed)
        Task { await flushBoard(vault, revision: revision) }
    }

    private func queueBoard(_ layout: PinBoard, changed: Set<UUID>) -> Int {
        boardRevision += 1
        libraryBoard.commit(layout, changed: changed, path: canvasCollection)
        pendingBoardChanges[canvasCollection ?? "", default: []].formUnion(changed)
        return boardRevision
    }

    private func flushBoard(_ vault: EncryptedVault, revision: Int) async {
        guard self.vault === vault, revision == boardRevision, !pendingBoardChanges.isEmpty else { return }
        do {
            let saved = try await vault.saveBoard(libraryBoard, changes: pendingBoardChanges)
            guard self.vault === vault, revision == boardRevision else { return }
            pendingBoardChanges.removeAll()
            libraryBoard = saved
            boardError = nil
        } catch {
            guard self.vault === vault, revision == boardRevision else { return }
            boardError = "Canvas edits are waiting to sync. " + error.localizedDescription
        }
    }

    public func reloadSearchResults() async throws {
        guard isUnlocked else { return }
        if selectedFilter == .inbox { selectedFolder = nil }
        searchRevision += 1
        let revision = searchRevision
        let started = searchQuery.isEmpty ? nil : ContinuousClock.now
        let results = try await searchIndex.search(
            query: searchQuery,
            filter: selectedFilter,
            limit: searchResultLimit,
            sort: sortMode,
            folder: folderSelection.count > 1 ? nil : selectedFolder,
            folders: folderSelection.count > 1 ? folderSelection : [], tagGroups: tagFolders.groups
        )
        if revision == searchRevision {
            let scope = StackGroup.scope(results, path: stackPath)
            if stackPath != scope.path { stackPath = scope.path }
            if stackChildren != scope.groups { stackChildren = scope.groups }
            selection.formIntersection(scope.pins.map(\.id))
            let nextScope = GalleryScope(filter: selectedFilter, folders: folderSelection, stack: stackPath, query: searchQuery)
            let normal: [Clip]
            if let seed = similarPin, scope.pins.contains(where: { $0.id == seed && $0.visual != nil }) {
                let local = localSignatures
                let ranked = await Task.detached(priority: .userInitiated) {
                    VisualRank.ordered(scope.pins, around: seed, local: local)
                }.value
                guard revision == searchRevision, isUnlocked, similarPin == seed else { return }
                normal = ranked
            } else {
                if similarPin != nil { similarPin = nil }
                normal = scope.pins
            }
            if nextScope != galleryScope { isShuffled = false; originalOrder = [] }
            galleryScope = nextScope
            if isShuffled {
                clips = Self.preservingOrder(normal, ids: clips.map(\.id))
            } else if sortMode == .custom, let key = nextScope.orderScope, let ids = galleryOrders[key] {
                clips = Self.preservingOrder(normal, ids: ids)
            } else {
                clips = normal
            }
            if let started { searchTiming.record(started.duration(to: .now)) }
            if let request = pendingReveal {
                pendingReveal = nil
                if nextScope.folders == [request.folder], nextScope.filter == .all, nextScope.query.isEmpty,
                   clips.contains(where: { $0.id == request.id }) {
                    galleryMemory.remember(request.id, in: nextScope)
                    collectionReveal = request.id
                }
            }
        }
    }

    private func reloadLibrary(for vault: EncryptedVault) async throws {
        let revision = vaultRevision
        let saved = try? await vault.savedSearches()
        let groups = try? await vault.tagFolders()
        let paths = try await searchIndex.folderNames()
        let names = CollectionTree.ordered(((try? await vault.collectionOrder()) ?? []) + paths)
        guard self.vault === vault, revision == vaultRevision else { return }
        if let saved { searches = saved }
        if let groups, groups != tagFolders { tagFolders = groups }
        folders = names
        folderSelection.formIntersection(names)
        if let selectedFolder, !names.contains(selectedFolder) {
            self.selectedFolder = nil
        }
        try await reloadSearchResults()
        let recent = try await searchIndex.search(query: "", limit: 12, sort: .newest)
        let count = try await searchIndex.clipCount()
        let status = await vault.status(clipCount: count, lastSyncedAt: Date())
        guard self.vault === vault, revision == vaultRevision else { return }
        recentClips = recent
        vaultStatus = status
        let counts = await searchIndex.sidebarCounts()
        if self.vault === vault, revision == vaultRevision, counts != sidebarCounts { sidebarCounts = counts }
    }

    func reorderGalleryPin(_ sourceID: UUID, relativeTo targetID: UUID) async -> Bool {
        guard isUnlocked, !reorderingGallery, !selecting || selection == [sourceID],
              let vault, let key = galleryScope.orderScope,
              galleryScope.query == searchQuery, galleryScope.filter == selectedFilter, galleryScope.folders == folderSelection,
              galleryScope.stack == stackPath, let ids = GalleryOrder.moving(sourceID, to: targetID, in: clips.map(\.id)) else { return false }
        reorderingGallery = true
        defer { reorderingGallery = false }
        do {
            let order = GalleryOrder(scope: key, ids: ids)
            let stored = try await vault.saveGalleryOrder(order, at: galleryOrderURL(for: vault))
            guard self.vault === vault, isUnlocked else { return false }
            galleryOrders = Dictionary(stored.map { ($0.scope, $0.ids) }, uniquingKeysWith: { _, last in last })
            if galleryScope.orderScope == key, searchQuery.isEmpty, galleryScope.filter == selectedFilter,
               galleryScope.folders == folderSelection, galleryScope.stack == stackPath {
                resetShuffle()
                preferences.sortMode = .custom
                appearance.set(SortMode.custom.rawValue, forKey: "browseSort")
                savePreferences()
                try await reloadSearchResults()
            }
            return true
        } catch {
            if self.vault === vault, isUnlocked { lastError = error.localizedDescription }
            return false
        }
    }

    public func setSortMode(_ mode: SortMode) {
        guard SortMode.browseModes.contains(mode), preferences.sortMode != mode else { return }
        resetShuffle()
        preferences.sortMode = mode
        appearance.set(mode.rawValue, forKey: "browseSort")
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

    func quickMatches(_ text: String) async -> [SearchIndex.QuickMatch] {
        guard isUnlocked, let vault else { return [] }
        let result = try? await searchIndex.quickMatches(text)
        guard !Task.isCancelled, isUnlocked, self.vault === vault else { return [] }
        return result ?? []
    }

    public func linkedPin(_ id: UUID) async -> Clip? {
        guard isUnlocked, let vault else { return nil }
        let match = await searchIndex.activePins([id]).first
        guard isUnlocked, self.vault === vault else { return nil }
        return match
    }

    public func loadPreview(for rawURL: String) {
        clearPreview()
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let inputURL = PostExtractor.normalizeInputURL(trimmed) else { return }

        let rule = captureMode(for: trimmed)
        guard rule != .link, rule != .ask else { return }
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
                let media = await extractor.downloadPreviewMedia(candidates: draft.mediaCandidates, options: options, includeStreams: false)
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

    public func saveNote(_ draft: LibraryNote, newID: UUID = UUID(), source: URL? = nil, destination: String? = nil) async throws {
        guard let vault, isUnlocked, !isBusy else { throw NoteIssue.unavailable }
        try draft.validate()
        isBusy = true
        vaultRevision += 1
        defer { isBusy = false }
        let clip: Clip
        if let id = draft.id {
            guard let changed = try await vault.recordedEdit(id: id, { pin in try draft.apply(to: &pin) })
                else { throw NoteIssue.conflict }
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            history.record(LibraryEdit(title: "Edit Note", pins: [changed]))
            clip = changed.after
        } else {
            var note = Clip(id: newID, url: Clip.clipboardTextURL, title: draft.title, postText: draft.body,
                            rawExtractedText: draft.body, platform: "note", folder: canonicalFolder(selectedFolder))
            if let source {
                note.sourceLinks = [source.absoluteString]
                note.folder = canonicalFolder(destination)
            } else if !stackPath.isEmpty { note.stackPath = stackPath }
            try await vault.insertNote(note)
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            history.record(LibraryEdit(title: "Add Note", pins: [.added(note)]))
            clip = note
        }
        guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        await indexSavedClip(clip, in: vault)
    }

    func addSamples(_ gallery: SampleGallery,
                    fetch: (SampleGallery.Work) async throws -> Data = SampleGallery.fetch) async throws -> Int {
        guard let vault, isUnlocked, !isBusy else { throw NoteIssue.unavailable }
        isBusy = true
        defer { isBusy = false }
        let existing = Set(try await vault.loadAllClips().filter { $0.trashedAt == nil }.map(\.url))
        var downloads: [(SampleGallery.Work, Data)] = []
        for work in gallery.works where !existing.contains(work.source) {
            downloads.append((work, try await fetch(work)))
        }
        guard !downloads.isEmpty else { return 0 }
        var pins: [Clip] = []
        for (work, bytes) in downloads {
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            let file = try await vault.storeMedia(data: bytes, originalURL: work.image.absoluteString,
                mimeType: "image/jpeg", kind: .image, altText: work.title, originalFilename: "Met-\(work.id).jpg")
            pins.append(Clip(url: work.source, title: work.title, uploaderDisplayName: work.artist,
                             platform: "The Met", media: [file], archiveStatus: .complete,
                             folder: AppLanguage.text(gallery.rawValue)))
        }
        guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        vaultRevision += 1
        try await vault.insertSamples(pins)
        guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        history.record(LibraryEdit(title: "Sample Collections", pins: pins.map(PinEdit.added)))
        for pin in pins where self.vault === vault { await indexSavedClip(pin, in: vault) }
        return pins.count
    }

    #if os(macOS)
    public func saveHoveredFrame(_ media: ArchivedMedia, position: CGFloat, from pinID: UUID) async throws {
        guard position.isFinite, isUnlocked, !isBusy, let directory = vaultStatus?.vaultURL else {
            throw NoteIssue.unavailable
        }
        let data: Data
        if media.kind == .video, let url = await decryptedMediaTempURL(for: media) {
            let duration = try await AVURLAsset(url: url).load(.duration).seconds
            guard let time = MovieStill.previewTime(position, duration: duration) else { throw NoteIssue.unavailable }
            data = try await MovieStill.png(url: url, at: time)
        } else if media.mimeType.lowercased() == "image/gif" {
            let bytes = try await loadDecryptedMediaBytes(for: media)
            guard let frames = GIFFrames(bytes) else { throw NoteIssue.unavailable }
            let frame = try await frames.originalFrame(at: position)
            data = try await Task.detached(priority: .userInitiated) { try MovieStill.png(frame) }.value
        } else {
            throw NoteIssue.unavailable
        }
        let frame = PinAttachment(data: data, mimeType: "image/png", filename: "Frame.png")
        guard await saveMediaStill(frame, from: pinID, in: directory) != nil else { throw NoteIssue.unavailable }
    }
    #endif

    func saveMediaStill(_ frame: PinAttachment, from pinID: UUID, in directory: URL) async -> Clip? {
        guard let vault, isUnlocked, vaultStatus?.vaultURL == directory else { return nil }
        let active = await searchIndex.activePins([pinID]).first
        guard self.vault === vault, isUnlocked,
              let source = active ?? clips.first(where: { $0.id == pinID }) else { return nil }
        let address = ([source.url] + (source.sourceLinks ?? [])).compactMap { URL(string: $0) }.first {
            guard let scheme = $0.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = $0.host?.lowercased(), !host.isEmpty, host != "clipboard.local" else { return false }
            return $0.user == nil && $0.password == nil
        }
        return await savePost(rawURL: Clip.clipboardImageURL, tags: source.tags, folder: source.folder,
                              attachedFile: frame, importedCollections: source.additionalFolders ?? [], sourcePage: address)
    }

    public func savePost(
        rawURL: String,
        manualHandle: String? = nil,
        tags: [String] = [],
        notes: String = "",
        folder: String? = nil,
        attachedImageData: Data? = nil,
        attachedImageMime: String = "image/png",
        attachedFile: PinAttachment? = nil,
        importedAt: Date? = nil,
        importedCollections: [String] = [],
        archiveInBackground: Bool = false,
        sourcePage: URL? = nil,
        pinID: UUID = UUID(),
        captureChoice: CaptureMode? = nil,
        keepLinkOnFailure: Bool = false,
        duplicates: DuplicateSession? = nil,
        archiveFinished: (@MainActor (Clip?) -> Void)? = nil
    ) async -> Clip? {
        guard !isBusy, let vault else { return nil }
        isBusy = true
        vaultRevision += 1
        lastError = nil
        statusMessage = "Saving pin…"
        defer {
            isBusy = false
            statusMessage = nil
        }

        do {
            let attachment = attachedFile ?? attachedImageData.flatMap { bytes in
                bytes.isEmpty ? nil : PinAttachment(data: bytes, mimeType: attachedImageMime)
            }
            if let date = importedAt, date.timeIntervalSince1970.isFinite,
               let attachment, let filename = attachment.filename, !filename.isEmpty,
               notes.isEmpty, manualHandle == nil, rawURL == Clip.clipboardFileURL {
                let collections = Set(([folder] + importedCollections.map(Optional.some)).compactMap(canonicalFolder))
                let hash = await Task.detached(priority: .utility) { VaultCrypto.sha256Hex(attachment.data) }.value
                if let existing = await searchIndex.matchingImportedFile(hash: hash, filename: filename, collections: collections) {
                    guard self.vault === vault, isUnlocked else { return nil }
                    let originalDate = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
                    let expectedDate = Date(timeIntervalSince1970: floor(existing.savedAt.timeIntervalSince1970))
                    if expectedDate == originalDate {
                        archiveFinished?(existing)
                        return existing
                    }
                    if let change = try await vault.recordedEdit(id: existing.id, { current in
                        guard current.savedAt == expectedDate,
                              current.matchesImportedFile(hash: hash, filename: filename, collections: collections)
                        else { throw PinEdit.Conflict.changed }
                        current.savedAt = originalDate
                    }) {
                        guard self.vault === vault, isUnlocked else { return nil }
                        history.record(LibraryEdit(title: change.label, pins: [change]))
                        await indexSavedClip(change.after, in: vault)
                        archiveFinished?(change.after)
                        return change.after
                    }
                }
            }
            let options = ExtractionOptions(
                maxImagesPerPost: preferences.maxImagesPerPost,
                enablePlatformAPIFallbacks: preferences.enablePlatformAPIFallbacks
            )

            let input = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedInput = PostExtractor.normalizeInputURL(input)
            var requested = attachment == nil ? (captureChoice ?? captureMode(for: input)) : .media
            #if os(macOS)
            if requested == .ask, let normalizedInput, NSApp != nil {
                let prompt = NSAlert()
                prompt.messageText = AppLanguage.text("Save as")
                prompt.informativeText = normalizedInput.host ?? ""
                let choices: [CaptureMode] = [.media, .link, .both]
                for choice in choices { prompt.addButton(withTitle: AppLanguage.text(choice.rawValue)) }
                prompt.addButton(withTitle: AppLanguage.text("Cancel")).keyEquivalent = "\u{1b}"
                let index = prompt.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                guard choices.indices.contains(index), self.vault === vault, isUnlocked else { return nil }
                requested = choices[index]
            }
            #endif
            // Unattended imports must not download content awaiting a user decision.
            let rule: CaptureMode = requested == .ask ? .link : requested
            func checkDuplicate(_ key: String) -> Bool {
                appearance.bool(forKey: key) || (duplicates != nil && appearance.bool(forKey: "ask." + key))
            }
            func decide(_ pin: Clip, _ key: String) -> DuplicateSession.Response {
                if let duplicates, appearance.bool(forKey: "ask." + key) {
                    return duplicates.resolve(pin.displayTitle, defaults: appearance, key: key)
                }
                return .reuse
            }
            if let normalizedInput, attachment == nil, rule != .both, notes.isEmpty, manualHandle == nil,
               checkDuplicate("reuseWebLinks"),
               let original = await searchIndex.savedLink(normalizedInput.absoluteString, linkOnly: rule == .link),
               self.vault === vault, isUnlocked {
                let response = decide(original, "reuseWebLinks")
                guard self.vault === vault, isUnlocked, response != .later else { return nil }
                if response == .skip { return original }
                if response == .reuse {
                    let reused = try await reuse(original, folder: canonicalFolder(folder), tags: tags,
                                                 sources: sourcePage.map { [$0.absoluteString] } ?? [], in: vault)
                    archiveFinished?(reused)
                    return reused
                }
            }
            let preview = activePreview.flatMap { candidate -> LivePostPreview? in
                guard let normalizedInput,
                      normalizedInput == activePreviewInputURL || normalizedInput.absoluteString == candidate.draft.url
                else { return nil }
                return candidate
            }
            if isPreviewLoading { clearPreview() }
            let draft: ExtractedPostDraft
            var deferredURL: URL?
            var archivedMedia: [ArchivedMedia] = []

            if let attachment, rawURL == Clip.clipboardImageURL || rawURL == Clip.clipboardFileURL {
                draft = ExtractedPostDraft(
                    url: rawURL, title: attachment.filename ?? "Pasted Image", postText: "",
                    rawExtractedText: "", uploaderHandle: nil, uploaderDisplayName: nil,
                    platform: rawURL == Clip.clipboardFileURL ? "file" : "clipboard",
                    publishedAt: nil, mediaCandidates: [], archiveStatus: .complete
                )
                statusMessage = "Encrypting attachment…"
            } else if let normalizedInput, rule == .link {
                draft = PostExtractor.linkOnlyDraft(for: normalizedInput)
            } else if let normalizedInput, archiveInBackground, rule != .both {
                draft = preview?.draft ?? PostExtractor.linkOnlyDraft(for: normalizedInput)
                deferredURL = normalizedInput
            } else if let preview {
                draft = preview.draft
                statusMessage = "Encrypting media & post to vault…"
                archivedMedia = await archivePreviewMedia(preview, in: vault)
            } else if let normalizedInput, rule == .both || keepLinkOnFailure {
                draft = (try? await extractor.extractPost(from: rawURL, options: options))
                    ?? PostExtractor.linkOnlyDraft(for: normalizedInput)
                archivedMedia = await extractor.downloadAndEncryptMedia(candidates: draft.mediaCandidates, into: vault, options: options)
            } else if archiveInBackground, normalizedInput == nil, !input.isEmpty {
                draft = ExtractedPostDraft(
                    url: Clip.clipboardTextURL, title: "", postText: input, rawExtractedText: input,
                    uploaderHandle: nil, uploaderDisplayName: nil, platform: "note",
                    publishedAt: nil, mediaCandidates: [], archiveStatus: .complete
                )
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
                var pasted = try await vault.storeMedia(
                    data: attachment.data,
                    originalURL: attachment.kind == .image ? Clip.pastedImageSource : Clip.attachmentFileSource,
                    mimeType: attachment.mimeType,
                    kind: attachment.kind,
                    altText: attachment.kind == .image ? "Attached image" : nil,
                    originalFilename: attachment.filename
                )
                pasted.createdAt = attachment.createdAt
                if attachment.kind == .image, pasted.createdAt == nil {
                    pasted.createdAt = await Task.detached(priority: .utility) {
                        PinAttachment.photoDate(attachment.data)
                    }.value
                }
                if attachment.kind == .video || attachment.kind == .audio,
                   let url = tempMediaURL(for: attachment.data, mimeType: attachment.mimeType,
                                          cacheKey: pasted.sha256, filename: attachment.filename) {
                    pasted.durationSeconds = await PinAttachment.duration(at: url)
                }
                archivedMedia.insert(pasted, at: 0)
            }

            if let url = normalizedInput, deferredURL == nil, rule != .link, attachment == nil,
               !archivedMedia.contains(where: { $0.kind == .video }),
               let movie = await extractor.archiveMovie(url, height: appearance.integer(forKey: "youtubeHeight"),
                                                        limit: options.maxMediaBytes, vault: vault) {
                archivedMedia.insert(movie, at: 0)
            }
            let chosenHandle = Clip.normalizeHandle(manualHandle) ?? draft.uploaderHandle
            let archiveStatus: ArchiveStatus
            if deferredURL != nil {
                archiveStatus = .partial
            } else {
                archiveStatus = archivedMedia.isEmpty ? draft.archiveStatus : .complete
            }
            var record = Clip(
                id: pinID,
                url: draft.url,
                title: draft.title,
                postText: draft.postText,
                rawExtractedText: draft.rawExtractedText,
                uploaderHandle: chosenHandle,
                uploaderDisplayName: draft.uploaderDisplayName,
                platform: draft.platform,
                publishedAt: draft.publishedAt,
                savedAt: Date(timeIntervalSince1970: floor((importedAt ?? Date()).timeIntervalSince1970)),
                media: archivedMedia,
                tags: tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
                notes: notes,
                archiveStatus: archiveStatus,
                usedStructuredExtraction: draft.usedStructuredExtraction,
                folder: canonicalFolder(folder)
            )

            var importedPaths = Set(record.paths)
            let otherCollections = importedCollections.compactMap(canonicalFolder).filter { importedPaths.insert($0).inserted }
            if !otherCollections.isEmpty { record.additionalFolders = otherCollections }
            if let sourcePage, sourcePage.absoluteString != record.url, let host = sourcePage.host, !host.isEmpty,
               ["http","https"].contains(sourcePage.scheme?.lowercased()), sourcePage.user == nil, sourcePage.password == nil {
                record.sourceLinks = [sourcePage.absoluteString]
            }
            if rule == .link { record.linkAppearance = .title }
            let clip = record

            if checkDuplicate("reuseLocalFiles"), notes.isEmpty, chosenHandle == nil,
               clip.url == Clip.clipboardImageURL || clip.url == Clip.clipboardFileURL,
               let hash = clip.media.first?.sha256, let id = await searchIndex.matchingFile(hash),
               let existing = await searchIndex.activePins([id]).first,
               LibraryInventory.identity(existing) == "file:" + hash,
               self.vault === vault, isUnlocked {
                let response = decide(existing, "reuseLocalFiles")
                guard self.vault === vault, isUnlocked, response != .later else { return nil }
                if response == .skip { return existing }
                if response == .reuse {
                    let reused = try await reuse(existing, folder: clip.folder, tags: clip.tags,
                                                 sources: clip.sourceLinks ?? [], collections: clip.additionalFolders ?? [],
                                                 in: vault)
                    archiveFinished?(reused)
                    return reused
                }
            }
            var companion: Clip?
            if rule == .both, !archivedMedia.isEmpty, normalizedInput != nil {
                var card = Clip(url: clip.url, title: clip.displayTitle, platform: clip.platform,
                                tags: clip.tags, archiveStatus: .offlineLinkOnly, folder: clip.folder)
                card.linkAppearance = .title
                companion = card
            }
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            try await vault.saveCapture(clip, companion: companion)
            if self.vault === vault {
                history.record(LibraryEdit(title: "Add Pin", pins: ([clip] + [companion].compactMap { $0 }).map(PinEdit.added)))
                if let companion { await indexSavedClip(companion, in: vault) }
                clearPreview()
                #if os(macOS)
                await refreshBoard(vault, ids: [clip.id])
                #endif
                await indexSavedClip(clip, in: vault)
                if self.vault === vault && deferredURL == nil && rule != .link {
                    finishCapture(clip, draft: draft)
                }
            }
            if let url = deferredURL {
                pendingArchives += 1
                Task { [weak self] in
                    guard let self else { return }
                    defer { self.pendingArchives -= 1 }
                    let result = await self.archiveCapture(clip, from: url, preview: preview, options: options, in: vault)
                    if self.vault === vault && self.isUnlocked { archiveFinished?(result) }
                }
            }
            return clip
        } catch {
            self.lastError = error.localizedDescription
            return nil
        }
    }

    func consolidateFiles(_ group: [Clip]) async throws {
        guard let vault, isUnlocked, !isBusy, !editingBatch else { throw NoteIssue.unavailable }
        let edit = try LibraryInventory.consolidation(group)
        isBusy = true
        vaultRevision += 1
        defer { isBusy = false }
        let saved = try await vault.replay(edit, redo: true, requireActive: true)
        guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        history.record(edit)
        for pin in saved {
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            try await searchIndex.upsert(pin)
            if pin.trashedAt != nil { selection.remove(pin.id) }
        }
        try await reloadLibrary(for: vault)
    }

    private func reuse(_ original: Clip, folder: String?, tags: [String], sources: [String],
                       collections: [String] = [], in vault: EncryptedVault) async throws -> Clip {
        var copy = original
        let destinations = [folder].compactMap { $0 } + collections
        var memberships = Set(copy.paths)
        for path in destinations where memberships.insert(path).inserted {
            if copy.folder == nil { copy.folder = path }
            else { copy.additionalFolders = (copy.additionalFolders ?? []) + [path] }
        }
        for tag in tags.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            where !tag.isEmpty && !copy.tags.contains(tag) { copy.tags.append(tag) }
        for source in sources where source != copy.url && copy.sourceLinks?.contains(source) != true {
            guard let url = URL(string: source), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, url.user == nil, url.password == nil else { continue }
            copy.sourceLinks = (copy.sourceLinks ?? []) + [source]
        }
        clearPreview()
        guard copy != original else { return original }
        let edit = LibraryEdit(title: "Update Pin", pins: [.init(before: original, after: copy)])
        guard let result = try await vault.replay(edit, redo: true, requireActive: true).first,
              self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        history.record(edit)
        await indexSavedClip(result, in: vault)
        return result
    }

    public func containsPin(withID id: UUID) async -> Bool {
        guard let vault else { return false }
        return await vault.containsClip(id: id)
    }

    private func archivePreviewMedia(_ preview: LivePostPreview, in vault: EncryptedVault) async -> [ArchivedMedia] {
        var archived: [ArchivedMedia] = []
        for item in preview.media {
            if let media = try? await vault.storeMedia(
                data: item.data, originalURL: item.originalURL,
                mimeType: item.mimeType, kind: item.kind, altText: item.altText
            ) {
                archived.append(media)
            }
        }
        let pending = preview.draft.mediaCandidates.filter { candidate in
            candidate.kind == .video && !archived.contains { $0.originalURL == candidate.url }
        }
        if !pending.isEmpty {
            let options = ExtractionOptions(maxImagesPerPost: preferences.maxImagesPerPost,
                                            enablePlatformAPIFallbacks: preferences.enablePlatformAPIFallbacks)
            let videos = await extractor.downloadAndEncryptMedia(candidates: pending, into: vault, options: options)
            archived.insert(contentsOf: videos, at: 0)
        }
        return archived
    }

    private func archiveCapture(
        _ original: Clip, from url: URL, preview: LivePostPreview?,
        options: ExtractionOptions, in vault: EncryptedVault
    ) async -> Clip? {
        let draft: ExtractedPostDraft
        var media: [ArchivedMedia]
        if let preview {
            draft = preview.draft
            media = await archivePreviewMedia(preview, in: vault)
        } else {
            draft = (try? await extractor.extractPost(from: url.absoluteString, options: options))
                ?? PostExtractor.linkOnlyDraft(for: url)
            media = await extractor.downloadAndEncryptMedia(candidates: draft.mediaCandidates, into: vault, options: options)
        }

        if !media.contains(where: { $0.kind == .video }),
           let movie = await extractor.archiveMovie(url, height: appearance.integer(forKey: "youtubeHeight"),
                                                    limit: options.maxMediaBytes, vault: vault) {
            media.insert(movie, at: 0)
        }
        let captured = media
        do {
            if self.vault === vault { vaultRevision += 1 }
            guard let updated = try await vault.editClip(id: original.id, { clip in
                if clip.title == original.title { clip.title = draft.title }
                clip.postText = draft.postText
                clip.rawExtractedText = draft.rawExtractedText
                if clip.uploaderHandle == original.uploaderHandle {
                    clip.uploaderHandle = original.uploaderHandle ?? draft.uploaderHandle
                }
                clip.uploaderDisplayName = draft.uploaderDisplayName
                clip.platform = draft.platform
                clip.publishedAt = draft.publishedAt
                clip.usedStructuredExtraction = draft.usedStructuredExtraction
                clip.media += captured
                clip.archiveStatus = clip.media.isEmpty ? draft.archiveStatus : .complete
            }), self.vault === vault else { return nil }
            await indexSavedClip(updated, in: vault)
            if self.vault === vault { finishCapture(updated, draft: draft) }
            return updated
        } catch {
            if self.vault === vault { self.lastError = "Pin saved. Media archiving failed. \(error.localizedDescription)" }
            return nil
        }
    }

    private var retryTask: Task<Void, Never>?

    private func finishCapture(_ clip: Clip, draft: ExtractedPostDraft) {
        guard !draft.retrySuppressed else { return }
        guard let date = draft.retryAfter, clip.media.isEmpty, let url = URL(string: clip.url),
              CaptureService.match(url) == .instagram else {
            scheduleSnapshot(clip)
            return
        }
        var jobs = CaptureRetry.load(appearance).filter { $0.id != clip.id }
        for i in jobs.indices { jobs[i].date = max(jobs[i].date, date) }
        jobs.append(CaptureRetry(clip, after: date))
        CaptureRetry.save(jobs, to: appearance)
        retryTask?.cancel()
        retryTask = nil
        scheduleRetries()
    }

    private func scheduleRetries() {
        guard retryTask == nil, isUnlocked, let source = vault,
              let date = CaptureRetry.load(appearance).map(\.date).min() else { return }
        retryTask = Task(priority: .utility) { [weak self, weak source] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) }
            catch { return }
            guard let self, let source, self.vault === source, !Task.isCancelled else { return }
            await self.retryDueCapture()
            guard !Task.isCancelled, self.vault === source else { return }
            self.retryTask = nil
            self.scheduleRetries()
        }
    }

    func retryDueCapture(now: Date = Date()) async {
        guard let source = vault, isUnlocked, !Task.isCancelled else { return }
        let defaults = appearance
        var jobs = CaptureRetry.load(defaults)
        guard let i = jobs.indices.min(by: { jobs[$0].date < jobs[$1].date }), jobs[i].date <= now else { return }
        var job = jobs.remove(at: i)
        // Space out a batch of saved posts even after a long suspension.
        for i in jobs.indices { jobs[i].date = max(jobs[i].date, now.addingTimeInterval(60)) }
        job.attempts += 1
        job.date = now.addingTimeInterval(job.attempts == 1 ? 1800 : 7200)
        if job.attempts < 3 { jobs.append(job) }
        CaptureRetry.save(jobs, to: defaults)
        let current = job
        func complete() {
            CaptureRetry.save(CaptureRetry.load(defaults).filter { $0.id != current.id }, to: defaults)
        }
        guard let pin = await searchIndex.activePins([job.id]).first, job.matches(pin),
              let url = URL(string: pin.url), CaptureService.match(url) == .instagram,
              captureMode(for: pin.url) != .link else { complete(); return }
        guard vault === source, isUnlocked, !Task.isCancelled else { return }
        let options = ExtractionOptions(maxImagesPerPost: preferences.maxImagesPerPost, enablePlatformAPIFallbacks: false)
        guard let draft = try? await extractor.extractPost(from: pin.url, options: options),
              vault === source, isUnlocked, !Task.isCancelled else { return }
        if let date = draft.retryAfter {
            var remaining = CaptureRetry.load(defaults)
            for i in remaining.indices { remaining[i].date = max(remaining[i].date, date) }
            CaptureRetry.save(remaining, to: defaults)
            return
        }
        if draft.retrySuppressed { complete(); return }
        guard draft.archiveStatus != .offlineLinkOnly else { return }
        let media = await extractor.downloadAndEncryptMedia(candidates: draft.mediaCandidates, into: source, options: options)
        guard vault === source, isUnlocked, !Task.isCancelled, !media.isEmpty else { return }
        do {
            vaultRevision += 1
            let updated = try await source.editClip(id: current.id) { clip in
                guard current.matches(clip) else { throw NoteIssue.unavailable }
                if clip.title == url.host || clip.title.isEmpty { clip.title = draft.title }
                if clip.postText.isEmpty { clip.postText = draft.postText }
                if clip.rawExtractedText.isEmpty { clip.rawExtractedText = draft.rawExtractedText }
                clip.uploaderHandle = clip.uploaderHandle ?? draft.uploaderHandle
                clip.uploaderDisplayName = clip.uploaderDisplayName ?? draft.uploaderDisplayName
                clip.publishedAt = clip.publishedAt ?? draft.publishedAt
                clip.media = media
                clip.archiveStatus = .complete
            }
            complete()
            if let updated, vault === source, isUnlocked {
                await indexSavedClip(updated, in: source)
            }
        } catch NoteIssue.unavailable { complete() }
        catch { return }
    }

    private func indexSavedClip(_ clip: Clip, in vault: EncryptedVault) async {
        guard self.vault === vault, isUnlocked else { return }
        do {
            try await searchIndex.upsert(clip)
            guard self.vault === vault, isUnlocked else { return }
            try await reloadLibrary(for: vault)
        } catch {
            if self.vault === vault { self.lastError = "Pin saved. The library needs a refresh. \(error.localizedDescription)" }
        }
    }

    @Published public var rotationError: String?

    /// Prepare the complete selection before committing one undoable vault edit.
    func rotateStills(_ pins: [Clip], clockwise: Bool) async throws {
        let targets = pins.filter(\.canRotateStills)
        guard !targets.isEmpty, Set(targets.map(\.id)).count == targets.count,
              isUnlocked, let vault, !isBusy, !editingBatch else { throw NoteIssue.unavailable }
        isBusy = true
        editingBatch = true
        defer { isBusy = false; editingBatch = false }
        func check() throws {
            try Task.checkCancellation()
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        }
        let framing = ImageFraming(turns: clockwise ? 1 : -1)
        var edits: [PinEdit] = []
        for pin in targets {
            var updated = pin
            var originals = pin.imageOriginals ?? [:]
            for (index, media) in pin.media.enumerated() {
                try check()
                let data = try await vault.loadMediaData(for: media)
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(source) == 1 else { throw NoteIssue.unavailable }
                let bytes = try await framing.png(data)
                try check()
                let base = ((media.filename ?? "Image") as NSString).deletingPathExtension
                let next = try await vault.storeMedia(data: bytes, originalURL: media.originalURL,
                    mimeType: "image/png", altText: media.altText, originalFilename: base + ".png")
                originals[next.id.uuidString] = originals.removeValue(forKey: media.id.uuidString) ?? media
                updated.media[index] = next
                if index == 0 { updated.visual = try? await VisualInfo.analyze(bytes) }
            }
            updated.imageOriginals = originals
            edits.append(PinEdit(before: pin, after: updated))
        }
        try check()
        vaultRevision += 1
        let edit = LibraryEdit(title: AppLanguage.text(clockwise ? "Rotate Right" : "Rotate Left"), pins: edits)
        let saved = try await vault.replay(edit, redo: true, requireActive: true)
        guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        history.record(edit)
        for pin in saved {
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            try await searchIndex.upsert(pin)
        }
        try await reloadLibrary(for: vault)
    }

    @discardableResult
    func adjustImage(pinID: UUID, media: ArchivedMedia, framing: ImageFraming?,
                     authorized: @MainActor () -> Bool = { true }) async throws -> UUID {
        guard isUnlocked, let vault, !isBusy, !editingBatch, authorized(),
              media.kind == .image, media.mimeType.lowercased() != "image/gif" else { throw NoteIssue.unavailable }
        isBusy = true
        defer { isBusy = false }
        guard let pin = await searchIndex.activePins([pinID]).first,
              let index = pin.media.firstIndex(of: media), self.vault === vault,
              isUnlocked, authorized() else { throw PinEdit.Conflict.changed }
        let original = pin.imageOriginals?[media.id.uuidString]
        let replacement: ArchivedMedia
        let bytes: Data
        if let framing {
            let data = try await vault.loadMediaData(for: media)
            bytes = try await framing.png(data)
            guard self.vault === vault, isUnlocked, authorized(), !Task.isCancelled else { throw NoteIssue.unavailable }
            let base = ((media.filename ?? "Image") as NSString).deletingPathExtension
            replacement = try await vault.storeMedia(data: bytes, originalURL: media.originalURL,
                mimeType: "image/png", altText: media.altText, originalFilename: base + ".png")
        } else {
            guard let original else { throw PinEdit.Conflict.changed }
            replacement = original
            bytes = try await vault.loadMediaData(for: original)
        }
        let primary = pin.media.first(where: { $0.kind == .image })?.id == media.id
        let info = primary ? (try? await VisualInfo.analyze(bytes)) : nil
        guard self.vault === vault, isUnlocked, authorized(), !Task.isCancelled else { throw NoteIssue.unavailable }
        vaultRevision += 1
        guard let edit = try await vault.recordedEdit(id: pinID, { latest in
            guard latest.trashedAt == nil, !latest.isArchived, latest.media.indices.contains(index),
                  latest.media[index] == media, latest.imageOriginals?[media.id.uuidString] == original
                else { throw PinEdit.Conflict.changed }
            var originals = latest.imageOriginals ?? [:]
            originals.removeValue(forKey: media.id.uuidString)
            if framing != nil { originals[replacement.id.uuidString] = original ?? media }
            latest.imageOriginals = originals.isEmpty ? nil : originals
            latest.media[index] = replacement
            if primary { latest.visual = info }
        }), self.vault === vault, isUnlocked else { throw PinEdit.Conflict.changed }
        let record = LibraryEdit(title: framing == nil ? "Revert Image" : "Edit Image", pins: [edit])
        history.record(record)
        await indexSavedClip(edit.after, in: vault)
        return record.id
    }

    public func updateClip(_ clip: Clip) async {
        await editClip(id: clip.id) { $0 = clip }
    }

    func prepareTransfer(_ roots: Set<String>) async -> EncryptedVault.BranchTransfer? {
        guard let vault, isUnlocked, !isBusy else { return nil }
        do {
            let branch = try await vault.prepareBranch(roots)
            guard self.vault === vault, isUnlocked else { return nil }
            return branch
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func transferPins(_ pins: [Clip], to folder: URL, move: Bool,
                      branch: EncryptedVault.BranchTransfer? = nil,
                      onProgress: (Int) -> Void) async throws -> (count: Int, retained: Bool) {
        guard let vault, isUnlocked, !isBusy else { throw NoteIssue.unavailable }
        isBusy = true
        vaultRevision += 1
        defer { isBusy = false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard root != vaultStatus?.vaultURL.standardizedFileURL.resolvingSymlinksInPath(),
              ["clips","media","vault-meta.json"].allSatisfy({ name in
                  (try? root.appendingPathComponent(name).resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
              }) else { throw EncryptedVaultError.missingVault }
        let keys = appSupportDirectory.appendingPathComponent("Vault Keys", isDirectory: true)
        let destination = try EncryptedVault(vaultURL: folder, locationKind: .customFolder,
            keyStore: LocalVaultKeyStore(directory: keys, vaultURL: folder), openExisting: true)
        guard await destination.isUnlocked else { throw EncryptedVaultError.vaultLocked }
        if let branch {
            guard self.vault === vault, isUnlocked, branch.source == vault.vaultURL, pins == branch.pins else {
                throw NoteIssue.conflict
            }
            try Task.checkCancellation()
            try await destination.receiveBranch(branch)
        }
        var count = 0
        for (index, pin) in pins.enumerated() {
            guard self.vault === vault, isUnlocked, !Task.isCancelled else { break }
            do {
                let changed = try await vault.transfer(pin, to: destination, move: move, branch: branch)
                guard self.vault === vault else { throw NoteIssue.unavailable }
                if let changed { try await searchIndex.upsert(changed) }
                count += 1
            } catch { /* Incomplete copies never authorize removing a source. */ }
            onProgress(index + 1)
        }
        guard self.vault === vault else { throw NoteIssue.unavailable }
        var retained = false
        if let branch, move {
            retained = true
            if count == pins.count, isUnlocked, !Task.isCancelled {
                retained = (try? await vault.finishMovingBranch(branch)) != true
            }
        }
        try await reloadLibrary(for: vault)
        return (count, retained)
    }

    private var snapshotStyle: LinkAppearance {
        appearance.string(forKey: "linkAppearance").flatMap(LinkAppearance.init(rawValue:)) ?? .snapshot
    }

    func missingSnapshots() async -> [SnapshotQueue.Job] {
        guard isUnlocked else { return [] }
        return await searchIndex.missingSnapshots(style: snapshotStyle)
    }

    func scheduleSnapshot(_ clip: Clip) {
        guard isUnlocked, appearance.bool(forKey: "autoLinkSnapshots"),
              WebSnapshot.eligible(clip, style: snapshotStyle) else { return }
        startSnapshots([.init(clip)])
    }

    func startSnapshots(_ jobs: [SnapshotQueue.Job], explicit: Bool = false) {
        guard isUnlocked, let vault else { return }
        snapshots.enqueue(jobs, explicit: explicit) { [weak self] job in
            guard let self, !Task.isCancelled, self.isUnlocked, self.vault === vault,
                  let pin = await self.searchIndex.activePins([job.id]).first,
                  self.vault === vault, !Task.isCancelled, job.url == pin.url,
                  WebSnapshot.eligible(pin, style: self.snapshotStyle) else { return .skipped }
            return await self.snapshot(pin, background: true) ? .saved : .retry
        }
    }

    func snapshot(_ clip: Clip, background: Bool = false) async -> Bool {
        guard let vault, isUnlocked, let url = WebSnapshot.link(clip) else { return false }
        do {
            let result = try await WebSnapshot.capture(url)
            if background && !WebSnapshot.eligible(clip, style: snapshotStyle) { return false }
            guard self.vault === vault, isUnlocked, !Task.isCancelled else { return false }
            let media = try await vault.storeMedia(data: result.bytes, originalURL: clip.url,
                mimeType: "image/jpeg", originalFilename: "Website.jpg")
            guard self.vault === vault, isUnlocked, !Task.isCancelled else { return false }
            vaultRevision += 1
            guard let edit = try await vault.recordedEdit(id: clip.id, { current in
                if background && (current.isArchived || current.savedSnapshot != nil) { throw PinEdit.Conflict.changed }
                try current.setSnapshot(media, matching: clip, automatic: background, title: result.title)
            }), self.vault === vault else { return false }
            if !background { history.record(LibraryEdit(title: "Capture Website", pins: [edit])) }
            await indexSavedClip(edit.after, in: vault)
            return true
        } catch {
            if !background && self.vault === vault && !Task.isCancelled { lastError = error.localizedDescription }
            return false
        }
    }

    public func editClip(id: UUID, _ edit: @Sendable (inout Clip) -> Void) async {
        guard let vault else { return }
        vaultRevision += 1
        do {
            guard let change = try await vault.recordedEdit(id: id, { clip in
                edit(&clip)
                clip.uploaderHandle = Clip.normalizeHandle(clip.uploaderHandle)
            }), self.vault === vault else { return }
            self.lastError = nil
            history.record(LibraryEdit(title: change.label, pins: [change]))
            await indexSavedClip(change.after, in: vault)
        } catch {
            if self.vault === vault { self.lastError = error.localizedDescription }
        }
    }

    func batch(_ ids: [UUID], edit: @Sendable (Int, inout Clip) throws -> Void) async -> Bool {
        guard let vault, isUnlocked else { return false }
        vaultRevision += 1
        guard !editingBatch else { return false }
        editingBatch = true
        var edits = [PinEdit]()
        defer {
            editingBatch = false
            if self.vault === vault, isUnlocked, let first = edits.first {
                history.record(LibraryEdit(title: first.label, pins: edits))
            }
        }
        var failures = 0
        for (index, id) in ids.enumerated() {
            guard self.vault === vault, isUnlocked, !Task.isCancelled else { return false }
            do {
                guard let updated = try await vault.recordedEdit(id: id, { try edit(index, &$0) }),
                      self.vault === vault, isUnlocked else { failures += 1; continue }
                edits.append(updated)
                try await searchIndex.upsert(updated.after)
                selection.remove(id)
            } catch { failures += 1 }
        }
        guard self.vault === vault else { return false }
        do { try await reloadLibrary(for: vault) }
        catch { lastError = error.localizedDescription; return false }
        if failures > 0 { lastError = "Could not save \(failures) pins."; return false }
        selecting = false
        return true
    }

    public func toggleFavorite(_ clip: Clip) async {
        await editClip(id: clip.id) { $0.isFavorite.toggle() }
    }

    func tagCounts() async -> TagCounts {
        guard isUnlocked, let vault, let pins = try? await searchIndex.search(query: "", limit: -1) else { return TagCounts() }
        let result = await Task.detached { TagCounts(pins) }.value
        return self.vault === vault && isUnlocked ? result : TagCounts()
    }

    func editTagFolders(_ change: TagFolders.Change) async throws {
        guard isUnlocked, let vault else { throw EncryptedVaultError.vaultLocked }
        let before = try await vault.tagFolders()
        let result = try await vault.editTagFolders(change)
        guard self.vault === vault, isUnlocked else { return }
        if before != result { history.record(LibraryEdit(title: "Tag Folder", pins: [], tags: (before,result))) }
        tagFolders = result
        try await reloadSearchResults()
    }

    func copyCollectionReferences(_ paths: Set<String>) async {
        guard let vault, isUnlocked, !paths.isEmpty else { return }
        do {
            let pins = try await searchIndex.search(query: "", limit: -1, folders: paths)
            guard self.vault === vault, isUnlocked else { return }
            guard !pins.isEmpty else { lastError = "No active pins in these collections."; return }
            let text = Clip.agentReferences(pins)
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
        } catch { lastError = error.localizedDescription }
    }

    private func drainBoard(_ vault: EncryptedVault) async throws {
        await flushBoard(vault, revision: boardRevision)
        guard self.vault === vault, isUnlocked, pendingBoardChanges.isEmpty else {
            throw CollectionChange.Failure.pending
        }
    }

    func changeCollections(_ action: CollectionChange, selected: Set<String>) async {
        guard isUnlocked, let vault else { return }
        do {
            try await drainBoard(vault)
            let plan = try await vault.changeCollections(action, selected: selected)
            guard self.vault === vault, isUnlocked else { return }
            if let edit = plan.history { history.record(edit) }
            let mapped = Set(folderSelection.map { plan.changed[$0] ?? $0 }.filter { !$0.isEmpty })
            selectedFolder = plan.order.first(where: mapped.contains)
            folderSelection = mapped
            // The incremental refresh updates affected entries and preserves the rest of the index.
            await refreshStateFromVault()
        } catch {
            guard self.vault === vault else { return }
            await refreshStateFromVault(rebuild: true)
            lastError = error.localizedDescription
        }
    }

    func saveCollections(_ names: [String]) async {
        guard isUnlocked, let vault else { return }
        do {
            let before = try await vault.collectionOrder()
            let result = try await vault.saveCollectionOrder(names)
            guard self.vault === vault, isUnlocked else { return }
            if before != result { history.record(LibraryEdit(title: "Collections", pins: [], folders: (before,result))) }
            folders = CollectionTree.ordered(result + folders)
        } catch { lastError = error.localizedDescription }
    }

    public func moveClip(_ clip: Clip, toFolder folder: String?) async {
        let name = canonicalFolder(folder)
        guard folder == nil || name != nil else { return }
        await editClip(id: clip.id) { $0.moveToCollection(name) }
    }

    private func canonicalFolder(_ folder: String?) -> String? {
        guard let name = folder?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return folders.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
    }

    public func toggleArchived(_ clip: Clip) async {
        await editClip(id: clip.id) { $0.isArchived.toggle() }
    }

    public func deleteClip(_ clip: Clip) async {
        guard let vault else { return }
        vaultRevision += 1
        do {
            try await vault.deleteClip(clip)
            guard self.vault === vault else { return }
            history.removeDeleted(clip.id)
            try await searchIndex.delete(id: clip.id)
            try await reloadLibrary(for: vault)
            self.lastError = nil
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    #if os(macOS)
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
    #endif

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

    #if os(macOS)
    func galleryDragProvider(for clip: Clip) -> NSItemProvider {
        let item = galleryDragItem(for: clip)
        let provider = NSItemProvider()
        provider.register(CollectionDrag.pin(clip.id))
        guard let file = item.file else { return provider }
        provider.suggestedName = file.filename
        provider.registerFileRepresentation(for: file.type, visibility: .all) { completion in
            let reply = GalleryDragReply(complete: completion)
            let progress = Progress(totalUnitCount: 1)
            let task = Task { @MainActor in
                do { reply.complete(try await file.write(), false, nil) }
                catch { reply.complete(nil, false, error) }
                progress.completedUnitCount = 1
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
        return provider
    }

    func galleryDragItem(for clip: Clip) -> GalleryDragItem {
        GalleryDragItem(id: clip.id, file: galleryDragFile(for: clip))
    }

    private func galleryDragFile(for clip: Clip) -> GalleryDragFile? {
        guard isUnlocked, let vault else { return nil }
        let title = ArchivedMedia.validBase(clip.displayTitle) ? clip.displayTitle : "myPins-\(clip.id.uuidString.prefix(8))"
        let filename: String
        let mimeType: String
        let type: UTType
        let contents: @MainActor @Sendable (ClipStore) async throws -> (bytes: Data, cacheKey: String)
        if let media = clip.media.first {
            filename = media.filename.flatMap { ArchivedMedia.validBase($0) ? $0 : nil }
                ?? "myPins-\(clip.id.uuidString.prefix(8)).\(Self.fileExtension(for: media.mimeType))"
            mimeType = media.mimeType
            type = UTType(mimeType: mimeType)
                ?? UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data
            contents = { store in (try await store.loadDecryptedMediaBytes(for: media), media.sha256) }
        } else if let link = BasicClipsShortcut.webURL(for: clip) {
            filename = "\(title).webloc"
            mimeType = "application/x-webloc"
            type = BasicClipsDrop.webLocationType
            contents = { _ in
                let data = try BasicClipsDrop.webLocationData(for: link)
                return (data, "link-\(VaultCrypto.sha256Hex(data))")
            }
        } else if clip.url == Clip.clipboardTextURL {
            filename = "\(title).txt"
            mimeType = "text/plain"
            type = .utf8PlainText
            contents = { _ in
                let text = clip.postText.isEmpty ? clip.title : clip.postText
                let data = Data(text.utf8)
                return (data, "note-\(VaultCrypto.sha256Hex(data))")
            }
        } else {
            return nil
        }
        return GalleryDragFile(filename: filename, type: type) { [weak self, weak vault] in
            guard let self, let vault, self.vault === vault, self.isUnlocked else {
                throw EncryptedVaultError.vaultLocked
            }
            let asset = try await contents(self)
            try Task.checkCancellation()
            guard self.vault === vault, self.isUnlocked,
                  let file = self.tempMediaURL(for: asset.bytes, mimeType: mimeType,
                                               cacheKey: asset.cacheKey, filename: filename) else {
                throw CocoaError(.fileReadNoPermission)
            }
            return file
        }
    }
    #endif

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
                #if os(iOS)
                try data.write(to: target, options: [.atomic, .completeFileProtection])
                #else
                try data.write(to: target, options: .atomic)
                #endif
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

    public func exportRecoveryKey() async -> String? {
        guard let vault else { return nil }
        return try? await vault.currentRecoveryKeyBase64()
    }

    #if os(macOS)
    public func restoreFromThisMac() async {
        guard let vault else { return }
        do {
            guard try await vault.restoreLegacyKey(allowingInteraction: true) else {
                throw EncryptedVaultError.legacyKeyNotFound
            }
            guard self.vault === vault else { return }
            await refreshStateFromVault()
        } catch {
            guard self.vault === vault else { return }
            lastError = error.localizedDescription
        }
    }

    public func retryInitialCloudSetup() async {
        guard preferences.pendingInitialCloudSetup == true, isUnlocked, !isBusy, pendingArchives == 0,
              vault?.locationKind == .localFallback,
              let destination = try? EncryptedVault.iCloudDriveVaultURL() else { return }
        // Never merge independent encrypted libraries or switch away from offline saves.
        if FileManager.default.fileExists(atPath: destination.path) {
            guard let vault, let records = try? await vault.scanClips(),
                  records.clips.isEmpty, !records.downloadsPending,
                  !FileManager.default.fileExists(atPath: vault.vaultURL.appendingPathComponent("ink").path),
                  !FileManager.default.fileExists(atPath: vault.vaultURL.appendingPathComponent("canvas.enc").path),
                  !FileManager.default.fileExists(atPath: vault.vaultURL.appendingPathComponent("collection-layouts.enc").path),
                  CloudLibraryFolder.hasManifest(destination), self.vault === vault,
                  !isBusy, pendingArchives == 0 else { return }
            try? openVault(at: nil, locationKind: .iCloudDrive)
        } else {
            _ = try? await prepareIPhoneSync()
        }
    }

    public func prepareIPhoneSync() async throws -> String {
        guard let vault, isUnlocked else { throw EncryptedVaultError.vaultLocked }
        guard !isBusy, pendingArchives == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Wait for the current save or archive to finish, then try again."])
        }
        isBusy = true
        defer { isBusy = false }
        let destination = try EncryptedVault.iCloudDriveVaultURL()
        let destinationKeyStore = LocalVaultKeyStore(
            directory: appSupportDirectory.appendingPathComponent("Vault Keys", isDirectory: true), vaultURL: destination
        )
        let code = try await vault.prepareIPhoneSync(at: destination, destinationKeyStore: destinationKeyStore)
        if vault.locationKind != .iCloudDrive {
            try openVault(at: destination, locationKind: .iCloudDrive)
            if let syncedVault = self.vault {
                try await syncedVault.unlockWithRecoveryKey(code)
            }
        }
        isBusy = false
        await refreshStateFromVault()
        return code
    }
    #endif

    public func unlockWithTouchID(remember: Bool = false) async {
        guard let vault else { return }
        lastError = nil
        do {
            try await vault.unlockWithTouchID()
            guard self.vault === vault else { return }
            if remember {
                do { try await vault.rememberOnMac() }
                catch {
                    await refreshStateFromVault()
                    lastError = "Unlocked for this session. Couldn’t remember the vault on this Mac. \(error.localizedDescription)"
                    return
                }
            }
            await refreshStateFromVault()
        } catch {
            guard self.vault === vault else { return }
            lastError = "Couldn’t unlock the vault. Try Touch ID again or use your recovery information."
        }
    }

    public var canEnableTouchID: Bool {
        isUnlocked && vaultStatus?.hasTouchIDKey == false && TouchIDVaultKey.isAvailable
    }

    public func rememberOnMac() async {
        guard let vault, isUnlocked, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await vault.rememberOnMac()
            let updated = await vault.status(clipCount: vaultStatus?.clipCount ?? clips.count, lastSyncedAt: vaultStatus?.lastSyncedAt)
            guard self.vault === vault else { return }
            vaultStatus = updated
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func enableTouchID(reportError: Bool = true) async -> Bool {
        guard let vault, let status = vaultStatus, isUnlocked, !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        if reportError { lastError = nil }
        do {
            try await vault.enableTouchID()
            let updated = await vault.status(clipCount: status.clipCount, lastSyncedAt: status.lastSyncedAt)
            guard self.vault === vault else { return false }
            vaultStatus = updated
            return true
        } catch {
            if reportError, self.vault === vault { lastError = error.localizedDescription }
            return false
        }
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

#if os(macOS)
extension ClipStore {
    func assistantCall(_ tool: String, arguments: Data, token: UUID) async throws -> Data {
        let invalid = LiveIssue.message("Check the tool arguments and active pin IDs.")
        let conflict = LiveIssue.message("The library changed. Read the item again.")
        guard let vault, assistant.authorized(token), !isBusy, !editingBatch else { throw NoteIssue.unavailable }
        let input = try JSONDecoder().decode(LiveArguments.self, from: arguments)
        try input.validate()
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        func check() throws {
            guard self.vault === vault, assistant.authorized(token), !Task.isCancelled else { throw NoteIssue.unavailable }
        }
        switch tool {
        case "search_pins":
            let offset = input.offset ?? 0
            guard (0...100_000).contains(offset) else { throw invalid }
            let pins = try await searchIndex.search(query: input.query ?? "", limit: offset + 50, sort: .newest,
                                                    folder: input.folder, tagGroups: tagFolders.groups)
            try check()
            return try json(pins.dropFirst(offset).map { LiveArguments.fields($0, full: false) })
        case "list_collections": return try json(folders)
        case "open_collection":
            if let folder = input.folder, !folders.contains(folder) { throw invalid }
            guard assistant.showGallery?() == true else { throw LiveIssue.message("The Mac gallery is unavailable.") }
            openGalleryCollection(input.folder)
            try await reloadSearchResults()
            try check()
            return try json(["opened": input.folder as Any? ?? NSNull()])
        case "select_pins":
            guard let ids = input.ids, (1...100).contains(ids.count),
                  Set(ids).count == ids.count, selectedFilter != .trash else { throw invalid }
            let visible = Set(clips.filter { $0.trashedAt == nil }.map(\.id))
            guard Set(ids).isSubset(of: visible) else {
                throw LiveIssue.message("Open the collection containing these pins first.")
            }
            guard assistant.showGallery?() == true else { throw LiveIssue.message("The Mac gallery is unavailable.") }
            selecting = true
            selection = Set(ids)
            collectionReveal = ids.first
            return try json(["selected": ids.map(\.uuidString)])
        case "read_canvas":
            let offset = input.offset ?? 0
            guard (0...100_000).contains(offset), selectedFilter != .trash else { throw invalid }
            let placements = board.placements
            let rows = canvasItems.lazy.dropFirst(offset).prefix(100).compactMap { item -> [String:Any]? in
                guard let placement = placements[item.id], placement.removed != true else { return nil }
                var fields: [String:Any] = ["id": item.id.uuidString, "pin": item.pin.id.uuidString,
                    "x": placement.center.x, "y": placement.center.y, "scale": placement.scale, "angle": placement.angle]
                if let group = placement.group { fields["group"] = group.uuidString }
                return fields
            }
            return try json(["collection": canvasCollection as Any? ?? NSNull(), "placements": Array(rows)])
        case "arrange_canvas":
            guard let ids = input.ids, (2...100).contains(ids.count), Set(ids).count == ids.count,
                  let name = input.name, let arrangement = PinBoard.Arrangement(rawValue: name),
                  selectedFilter != .trash else { throw invalid }
            let scope = galleryScope
            try await drainBoard(vault)
            try check()
            guard scope == galleryScope else { throw conflict }
            let visible = Set(canvasItems.map(\.id))
            guard Set(ids).isSubset(of: visible), ids.allSatisfy({ id in
                guard let placement = board.placements[id] else { return false }
                return placement.removed != true && placement.group == nil
            }) else { throw LiveIssue.message("Choose visible, ungrouped canvas cards.") }
            let original = board
            var proposal = original
            proposal.arrange(ids, as: arrangement)
            let changed = ids.filter { proposal.placements[$0] != original.placements[$0] }
            if !changed.isEmpty {
                let revision = queueBoard(proposal, changed: Set(changed))
                await flushBoard(vault, revision: revision)
                try check()
                guard revision == boardRevision else { throw conflict }
                if boardError != nil { throw LiveIssue.message("Canvas edits are waiting to sync.") }
            }
            return try json(["changed": changed.map(\.uuidString)])
        case "list_tags":
            let pins = try await searchIndex.search(query: "", limit: -1)
            try check()
            return try json(Set(pins.flatMap(\.tags)).sorted())
        case "list_tag_folders": return try JSONEncoder().encode(tagFolders.groups)
        case "import_files":
            guard let files = input.files, (1...100).contains(files.count), assistant.importFolder != nil else {
                throw LiveIssue.message("Choose an import folder for this session and pass 1–100 filenames.")
            }
            var results = [[String:String]]()
            for name in files {
                try check()
                do {
                    let attachment = try await assistant.attachment(named: name)
                    let hash = await Task.detached { VaultCrypto.sha256Hex(attachment.data) }.value
                    let duplicate = await searchIndex.matchingFile(hash)
                    try check()
                    if let duplicate {
                        results.append(["file":name, "id":duplicate.uuidString, "status":"duplicate"])
                    } else if let saved = await savePost(rawURL: Clip.clipboardFileURL, tags: input.tags ?? [],
                                                          folder: input.folder, attachedFile: attachment) {
                        results.append(["file":name, "id":saved.id.uuidString, "status":"saved"])
                    } else { results.append(["file":name, "status":"failed"]) }
                } catch {
                    try check()
                    results.append(["file":name, "status":"unavailable"])
                }
            }
            return try json(results)
        case "create_note":
            guard let body = input.body else { throw invalid }
            var note = LibraryNote()
            note.title = input.title ?? ""
            note.body = body
            let id = UUID()
            try await saveNote(note, newID: id)
            try check()
            return try json(["id":id.uuidString])
        case "create_collection":
            guard let name = input.folder, !folders.contains(name) else { throw invalid }
            lastError = nil
            await saveCollections(folders + [name])
            try check()
            guard lastError == nil, folders.contains(name) else { throw conflict }
            return try json(["created":name])
        case "move_collection", "rename_collection", "duplicate_collection":
            guard let folder = input.folder, folders.contains(folder) else { throw invalid }
            let action: CollectionChange
            if tool == "move_collection" {
                guard let parent = input.parent, parent.isEmpty || folders.contains(parent) else { throw invalid }
                action = .move(parent)
            } else if tool == "rename_collection" {
                guard let name = input.name, !name.contains("/") else { throw invalid }
                action = .rename(name)
            } else { action = .duplicate }
            let plan = try action.plan([folder], paths: folders)
            lastError = nil
            await changeCollections(action, selected: [folder])
            try check()
            guard lastError == nil else { throw conflict }
            return try json(plan.changed)
        case "create_tag_folder", "rename_tag_folder", "move_tag", "dissolve_tag_folder":
            let action: TagFolders.Change
            if tool == "move_tag" {
                guard let tag = input.tag, let parent = input.parent else { throw invalid }
                action = .move(tag, parent.isEmpty ? nil : parent)
            } else {
                guard let folder = input.folder else { throw invalid }
                if tool == "create_tag_folder" { action = .create(folder) }
                else if tool == "rename_tag_folder", let name = input.name { action = .rename(folder,name) }
                else if tool == "dissolve_tag_folder", tagFolders.groups[folder] != nil { action = .dissolve(folder) }
                else { throw invalid }
            }
            try await editTagFolders(action)
            try check()
            return try JSONEncoder().encode(tagFolders.groups)
        case "undo_edit", "redo_edit":
            let redo = tool == "redo_edit"
            guard let change = redo ? history.redo.last : history.undo.last,
                  assistant.edits.contains(change.id), input.id == change.id else { throw conflict }
            await replayHistory(redo: redo)
            try check()
            guard (redo ? history.undo.last : history.redo.last)?.id == change.id else { throw conflict }
            return try json(["edit":change.id.uuidString])
        default: break
        }
        let ids = input.ids ?? input.id.map { [$0] } ?? []
        guard !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count,
              tool == "update_pins" || ids.count == 1 else { throw invalid }
        let pins = await searchIndex.activePins(ids)
        try check()
        guard pins.count == ids.count, let first = pins.first else { throw invalid }
        if tool == "open_pin" {
            guard assistant.reveal?(first) == true else { throw LiveIssue.message("The Mac library could not open this pin.") }
            return try json(["opened": first.id.uuidString])
        }
        if tool == "read_pin_preview" {
            let index = input.index ?? first.media.firstIndex(where: { $0.kind == .image }) ?? -1
            guard first.media.indices.contains(index), first.media[index].kind == .image else { throw invalid }
            let media = first.media[index]
            guard (1...32_000_000).contains(media.byteSize),
                  let original = try await vault.residentMedia(media), original.count <= 32_000_000 else {
                throw LiveIssue.message("This preview needs a locally available image up to 32 MB.")
            }
            try check()
            let jpeg = await Task.detached(priority: .utility) { LiveImagePreview.jpeg(original) }.value
            try check()
            guard let jpeg else { throw LiveIssue.message("The attachment could not be rendered as a still image.") }
            return try json(["type":"image","mimeType":"image/jpeg","data":jpeg.base64EncodedString()])
        }
        if tool == "read_pin" || tool == "read_note" {
            guard tool != "read_note" || first.url == Clip.clipboardTextURL else { throw invalid }
            return try json(LiveArguments.fields(first, full: true))
        }
        if ["crop_image","rotate_image","revert_image"].contains(tool) {
            let index = input.index ?? first.media.firstIndex(where: { $0.kind == .image }) ?? -1
            guard first.media.indices.contains(index) else { throw invalid }
            var adjustment: ImageFraming?
            if tool == "rotate_image" {
                guard let turns = input.turns, [-3,-2,-1,1,2,3].contains(turns) else { throw invalid }
                adjustment = ImageFraming(turns: turns)
            } else if tool == "crop_image" {
                let zoom = input.zoom ?? 1, ratio = input.ratio ?? 0
                let x = input.x ?? 0.5, y = input.y ?? 0.5
                guard (1...8).contains(zoom), (0...1).contains(x), (0...1).contains(y),
                      ratio == 0 || (0.05...20).contains(ratio), zoom > 1 || ratio > 0 else { throw invalid }
                adjustment = ImageFraming(zoom: zoom, x: x, y: y, ratio: ratio)
            }
            let id = try await adjustImage(pinID: first.id, media: first.media[index], framing: adjustment) {
                self.assistant.authorized(token)
            }
            try check()
            assistant.edits.insert(id)
            return try json(["edit":id.uuidString,"id":first.id.uuidString])
        }
        if tool == "refresh_thumbnail" {
            refreshThumbnail(first)
            return try json(["invalidated": first.media.count])
        }
        guard !editingBatch, !isBusy else { throw NoteIssue.unavailable }
        let changes = try pins.compactMap { pin -> PinEdit? in
            var copy = pin
            try input.apply(tool, to: &copy)
            return pin == copy ? nil : PinEdit(before: pin, after: copy)
        }
        guard !changes.isEmpty else { return try json(["changed":0]) }
        editingBatch = true
        defer { editingBatch = false }
        vaultRevision += 1
        let edit = LibraryEdit(title: "Assistant Edit", pins: changes)
        let saved = try await vault.replay(edit, redo: true, requireActive: true)
        guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
        history.record(edit)
        if assistant.authorized(token) { assistant.edits.insert(edit.id) }
        for pin in saved {
            guard self.vault === vault, isUnlocked else { throw NoteIssue.unavailable }
            try await searchIndex.upsert(pin)
        }
        try await reloadLibrary(for: vault)
        try check()
        return try json(["changed": saved.count, "ids": saved.map { $0.id.uuidString }, "edit": edit.id.uuidString] as [String:Any])
    }
}
#endif

#if os(macOS)
// NSItemProvider permits completion after the load handler returns. The callback has one consumer.
private struct GalleryDragReply: @unchecked Sendable {
    let complete: (URL?, Bool, (any Error)?) -> Void
}
#endif
