// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation

public struct VaultManifest: Codable, Sendable {
    public var version: Int = 1
    public var saltBase64: String?
    public var wrappedKeyBase64: String?
    public var keyCheckBase64: String?
    public var createdAt: Date

    public init(
        version: Int = 1,
        saltBase64: String? = nil,
        wrappedKeyBase64: String? = nil,
        createdAt: Date = Date()
    ) {
        self.version = version
        self.saltBase64 = saltBase64
        self.wrappedKeyBase64 = wrappedKeyBase64
        self.createdAt = createdAt
    }

    public var hasPassphraseSync: Bool {
        saltBase64 != nil && wrappedKeyBase64 != nil
    }
}

public enum VaultLocationKind: String, Sendable {
    case iCloudDrive = "iCloud Drive (E2EE)"
    case customFolder = "Custom Folder (E2EE)"
    case localFallback = "Local Vault (E2EE)"
}

public struct VaultStatus: Sendable {
    public let vaultURL: URL
    public let locationKind: VaultLocationKind
    public let clipCount: Int
    public let hasPassphraseBackup: Bool
    public let hasTouchIDKey: Bool
    public let unlocksAutomatically: Bool
    public let suggestRemembering: Bool
    public let lastSyncedAt: Date?
}

public enum EncryptedVaultError: Error, LocalizedError {
    case vaultLocked
    case noWrappedKeyInVault
    case wrongSyncPassphrase
    case wrongRecoveryKey
    case legacyKeyNotFound
    case touchIDUnavailable
    case touchIDVerificationFailed
    case recoveryNeedsDownloadedPin
    case iCloudDriveUnavailable
    case vaultContainsKeyDirectory
    case mediaNotFound(String)
    case missingVault
    case iCloudVaultAlreadyExists

    public var errorDescription: String? {
        switch self {
        case .vaultLocked:
            return "Vault is locked. Unlock with your Sync Passphrase or Recovery Key."
        case .noWrappedKeyInVault:
            return "No passphrase-protected key found in this iCloud vault."
        case .wrongSyncPassphrase:
            return "Incorrect Sync Passphrase for this iCloud vault."
        case .wrongRecoveryKey:
            return "This Recovery Key could not decrypt the vault."
        case .legacyKeyNotFound:
            return "No saved myPins vault key could be read on this Mac. Try the Mac where you first saved these pins."
        case .touchIDUnavailable:
            return "Set up Touch ID on this Mac to enable it for the vault."
        case .touchIDVerificationFailed:
            return "myPins couldn’t verify the Touch ID key. Try again."
        case .recoveryNeedsDownloadedPin:
            return "Recovery needs a downloaded pin or media file to verify the key. Try again after iCloud Drive downloads the vault, or use your Sync Passphrase."
        case .iCloudDriveUnavailable:
            return "iCloud Drive is unavailable on this Mac."
        case .vaultContainsKeyDirectory:
            return "Choose a vault folder outside the folder used for local vault keys."
        case .mediaNotFound(let name):
            return "Encrypted media blob not found: \(name)."
        case .missingVault:
            return "The selected folder does not have a myPins vault yet. Choose iCloud Drive → myPins after it has synced from your Mac."
        case .iCloudVaultAlreadyExists:
            return "iCloud Drive already contains a separate myPins vault. Open it in myPins on your Mac to connect that library, or move the existing folder in Finder before copying this library."
        }
    }
}

/// Manages a local or synced encrypted vault directory.
/// Every clip JSON and media binary is AES-256-GCM encrypted before being written to disk/iCloud.
public actor EncryptedVault {
    var verifiedCopies = Set<OfflineStamp>()
    public let vaultURL: URL
    public let locationKind: VaultLocationKind
    private let keyStore: KeyStoreProtocol
    private var touchIDKey: TouchIDVaultKey?
    private var masterKey: SymmetricKey?
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let files: VaultFileAccess
    private let folderScope: VaultFolderScope?

    public let clipsDirectory: URL
    public let mediaDirectory: URL
    public let manifestURL: URL

    public init(
        vaultURL: URL? = nil,
        locationKind: VaultLocationKind? = nil,
        keyStore: KeyStoreProtocol,
        protectNewKeyWithTouchID: Bool = false,
        openExisting: Bool = false,
        useSecurityScope: Bool = false,
        grantedFolder: URL? = nil
    ) throws {
        let resolved: (URL, VaultLocationKind) = if let vaultURL {
            (vaultURL, locationKind ?? .customFolder)
        } else {
            Self.defaultVaultLocation()
        }
        let clipsDir = resolved.0.appendingPathComponent("clips", isDirectory: true)
        let mediaDir = resolved.0.appendingPathComponent("media", isDirectory: true)
        let metaURL = resolved.0.appendingPathComponent("vault-meta.json")
        let fm = FileManager.default
        let access = VaultFileAccess(coordinated: resolved.1 == .iCloudDrive)
        let scope = try useSecurityScope ? VaultFolderScope(grantedFolder ?? resolved.0) : nil

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        if openExisting {
            guard fm.fileExists(atPath: metaURL.path)
                || fm.fileExists(atPath: resolved.0.appendingPathComponent(".vault-meta.json.icloud").path) else {
                throw EncryptedVaultError.missingVault
            }
        } else {
            try fm.createDirectory(at: clipsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        }

        let localKeyStore = keyStore as? LocalVaultKeyStore
        var touchIDKey = try localKeyStore?.readTouchIDKey()
        let initialKey: SymmetricKey?
        if let protectedKey = touchIDKey {
            initialKey = protectedKey.automatic == true ? try? protectedKey.unlock() : nil
        } else if let existingKey = try keyStore.loadKey() {
            if openExisting, let data = try? access.data(at: metaURL),
               let check = (try? dec.decode(VaultManifest.self, from: data))?.keyCheckBase64.flatMap({ Data(base64Encoded: $0) }) {
                initialKey = (try? VaultCrypto.open(check, using: existingKey)) == Self.keyCheck ? existingKey : nil
            } else {
                initialKey = existingKey
            }
        } else if openExisting {
            initialKey = nil
        } else {
            let manifestData = try? Data(contentsOf: metaURL)
            let manifest = manifestData.flatMap { try? dec.decode(VaultManifest.self, from: $0) }
            let clipFiles = try fm.contentsOfDirectory(atPath: clipsDir.path)
            let mediaFiles = try fm.contentsOfDirectory(atPath: mediaDir.path)
            let hasEncryptedFiles = clipFiles.contains { Self.isEncryptedFile($0, suffix: ".clip.enc") }
                || mediaFiles.contains { Self.isEncryptedFile($0, suffix: ".media.enc") }
            let hasCloudManifest = fm.fileExists(atPath: resolved.0.appendingPathComponent(".vault-meta.json.icloud").path)
            if !hasEncryptedFiles && !hasCloudManifest && manifest?.keyCheckBase64 == nil
                && (!fm.fileExists(atPath: metaURL.path) || manifest?.hasPassphraseSync == false) {
                let freshKey = VaultCrypto.generateMasterKey()
                if manifest == nil {
                    var fresh = VaultManifest()
                    if resolved.1 == .iCloudDrive {
                        fresh.keyCheckBase64 = try VaultCrypto.seal(Self.keyCheck, using: freshKey).base64EncodedString()
                    }
                    try enc.encode(fresh).write(to: metaURL, options: .withoutOverwriting)
                }
                if protectNewKeyWithTouchID, let localKeyStore,
                   let protectedKey = try? TouchIDVaultKey.wrap(freshKey, automatic: true),
                   (try? protectedKey.unlock()) == freshKey {
                    try localKeyStore.saveTouchIDKey(protectedKey)
                    touchIDKey = protectedKey
                } else {
                    try keyStore.saveKey(freshKey)
                }
                initialKey = freshKey
            } else {
                initialKey = nil
            }
        }

        self.vaultURL = resolved.0
        self.locationKind = resolved.1
        self.clipsDirectory = clipsDir
        self.mediaDirectory = mediaDir
        self.manifestURL = metaURL
        self.keyStore = keyStore
        self.touchIDKey = touchIDKey
        self.encoder = enc
        self.decoder = dec
        self.files = access
        self.folderScope = scope
        self.masterKey = initialKey
    }

    public static func defaultVaultLocation() -> (URL, VaultLocationKind) {
        (appSupportDirectory().appendingPathComponent("Vault", isDirectory: true), .localFallback)
    }

    static func appSupportDirectory() -> URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("myPins", isDirectory: true)
    }

    static func iCloudDriveVaultURL() throws -> URL {
        #if os(macOS)
        let fm = FileManager.default
        let iCloudDocs = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard fm.fileExists(atPath: iCloudDocs.path) else { throw EncryptedVaultError.iCloudDriveUnavailable }
        return iCloudDocs.appendingPathComponent("myPins", isDirectory: true)
        #else
        throw EncryptedVaultError.iCloudDriveUnavailable
        #endif
    }

    public var isUnlocked: Bool {
        masterKey != nil
    }

    public func currentRecoveryKeyBase64() throws -> String {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        return VaultCrypto.exportKeyBase64(masterKey)
    }

    public func currentManifest() -> VaultManifest {
        try? triggerUbiquitousDownloadIfNeeded(at: manifestURL)
        guard let data = try? files.data(at: manifestURL),
              let manifest = try? decoder.decode(VaultManifest.self, from: data) else {
            return VaultManifest()
        }
        return manifest
    }

    /// Protects the master key inside `vault-meta.json` using a user-chosen Sync Passphrase
    /// so any other Mac signed into the same iCloud Drive can decrypt the vault seamlessly.
    public func configureSyncPassphrase(_ passphrase: String) throws {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let salt = VaultCrypto.randomSalt()
        let wrappingKey = try VaultCrypto.deriveWrappingKey(passphrase: passphrase, salt: salt)
        let rawMaster = masterKey.withUnsafeBytes { Data($0) }
        let wrapped = try VaultCrypto.seal(rawMaster, using: wrappingKey)

        var manifest = currentManifest()
        manifest.saltBase64 = salt.base64EncodedString()
        manifest.wrappedKeyBase64 = wrapped.base64EncodedString()
        let data = try encoder.encode(manifest)
        try files.write(data, to: manifestURL)
    }

    public func unlockWithSyncPassphrase(_ passphrase: String) throws {
        let manifest = currentManifest()
        guard let saltB64 = manifest.saltBase64,
              let wrappedB64 = manifest.wrappedKeyBase64,
              let salt = Data(base64Encoded: saltB64),
              let wrapped = Data(base64Encoded: wrappedB64) else {
            throw EncryptedVaultError.noWrappedKeyInVault
        }
        let wrappingKey = try VaultCrypto.deriveWrappingKey(passphrase: passphrase, salt: salt)
        do {
            let rawMaster = try VaultCrypto.open(wrapped, using: wrappingKey)
            guard rawMaster.count == 32 else { throw VaultCryptoError.invalidKeyLength }
            let key = SymmetricKey(data: rawMaster)
            if touchIDKey == nil { try keyStore.saveKey(key) }
            self.masterKey = key
        } catch {
            throw EncryptedVaultError.wrongSyncPassphrase
        }
    }

    public func unlockWithRecoveryKey(_ base64: String) throws {
        guard masterKey == nil else { return }
        let key = try VaultCrypto.importKeyBase64(base64)
        if let check = currentManifest().keyCheckBase64.flatMap({ Data(base64Encoded: $0) }) {
            guard (try? VaultCrypto.open(check, using: key)) == Self.keyCheck else {
                throw EncryptedVaultError.wrongRecoveryKey
            }
            if touchIDKey == nil { try keyStore.saveKey(key) }
            masterKey = key
            return
        }
        try restoreKey(key, verifying: recoveryRecord())
    }

    private static let keyCheck = Data("myPins vault key check v1".utf8)

    #if os(macOS)
    /// Copies the encrypted archive into a new iCloud folder and links the unlocked key to that copy.
    /// The original library remains a backup. An existing independent library is never replaced.
    func prepareIPhoneSync(at destination: URL, destinationKeyStore: KeyStoreProtocol) throws -> String {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        var manifest = currentManifest()
        if manifest.keyCheckBase64 == nil {
            manifest.keyCheckBase64 = try VaultCrypto.seal(Self.keyCheck, using: masterKey).base64EncodedString()
        }
        let manifestData = try encoder.encode(manifest)
        if destination.standardizedFileURL.resolvingSymlinksInPath() == vaultURL.standardizedFileURL.resolvingSymlinksInPath() {
            try files.write(manifestData, to: manifestURL)
            return VaultCrypto.exportKeyBase64(masterKey)
        }
        guard !fileManager.fileExists(atPath: destination.path) else { throw EncryptedVaultError.iCloudVaultAlreadyExists }
        let stage = destination.deletingLastPathComponent()
            .appendingPathComponent(".mypins-sync-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: stage) }
        try copyRecords(in: clipsDirectory, into: stage.appendingPathComponent("clips"), suffix: ".clip.enc")
        try copyRecords(in: mediaDirectory, into: stage.appendingPathComponent("media"), suffix: ".media.enc")
        if fileManager.fileExists(atPath: inkDirectory.path) {
            try copyRecords(in: inkDirectory, into: stage.appendingPathComponent("ink"), suffix: ".ink.enc")
        }
        if !(try collectionOrder()).isEmpty {
            try files.data(at: collectionURL).write(to: stage.appendingPathComponent("collections.enc"), options: .atomic)
        }
        if !(try tagFolders()).groups.isEmpty {
            try files.data(at: tagsURL).write(to: stage.appendingPathComponent("tag-folders.enc"), options: .atomic)
        }
        if !(try savedSearches()).isEmpty {
            try files.data(at: searchesURL).write(to: stage.appendingPathComponent("searches.enc"), options: .atomic)
        }
        if try loadBoard() != nil {
            for url in [boardURL, layoutsURL] where fileManager.fileExists(atPath: url.path) {
                try files.data(at: url).write(to: stage.appendingPathComponent(url.lastPathComponent), options: .atomic)
            }
        }
        try manifestData.write(to: stage.appendingPathComponent("vault-meta.json"), options: .atomic)
        try fileManager.moveItem(at: stage, to: destination)
        if let localStore = destinationKeyStore as? LocalVaultKeyStore, let touchIDKey {
            try localStore.saveTouchIDKey(touchIDKey)
        } else {
            try destinationKeyStore.saveKey(masterKey)
        }
        return VaultCrypto.exportKeyBase64(masterKey)
    }

    private func copyRecords(in directory: URL, into destination: URL, suffix: String) throws {
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        for file in try files.files(in: directory) {
            let name = file.lastPathComponent
            if name.hasSuffix(suffix + ".icloud") {
                try? triggerUbiquitousDownloadIfNeeded(at: directory.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count))))
                throw EncryptedVaultError.recoveryNeedsDownloadedPin
            }
            guard name.hasSuffix(suffix), !name.hasPrefix(".") else { continue }
            try files.data(at: file).write(to: destination.appendingPathComponent(name), options: .atomic)
        }
    }
    #endif

    func unlockWithTouchID() throws {
        guard masterKey == nil else { return }
        guard let touchIDKey else { throw EncryptedVaultError.vaultLocked }
        masterKey = try touchIDKey.unlock()
    }

    func enableTouchID(
        wrap: @Sendable (SymmetricKey) throws -> TouchIDVaultKey = TouchIDVaultKey.wrap,
        authenticate: @Sendable (TouchIDVaultKey) throws -> SymmetricKey = {
            try $0.unlock(localizedReason: "Enable Touch ID for this myPins vault.")
        }
    ) throws {
        if let touchIDKey, touchIDKey.automatic != true { return }
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        guard let localKeyStore = keyStore as? LocalVaultKeyStore else {
            throw EncryptedVaultError.touchIDUnavailable
        }
        let protectedKey = try wrap(masterKey)
        guard try authenticate(protectedKey) == masterKey else {
            throw EncryptedVaultError.touchIDVerificationFailed
        }
        try localKeyStore.saveTouchIDKey(protectedKey)
        touchIDKey = protectedKey
    }

    func rememberOnMac(
        wrap: @Sendable (SymmetricKey) throws -> TouchIDVaultKey = { try TouchIDVaultKey.wrap($0, automatic: true) },
        verify: @Sendable (TouchIDVaultKey) throws -> SymmetricKey = { try $0.unlock() }
    ) throws {
        guard let masterKey, let local = keyStore as? LocalVaultKeyStore, touchIDKey != nil else {
            throw EncryptedVaultError.vaultLocked
        }
        let replacement = try wrap(masterKey)
        guard replacement.automatic == true, try verify(replacement) == masterKey else {
            throw EncryptedVaultError.touchIDVerificationFailed
        }
        try local.saveTouchIDKey(replacement)
        touchIDKey = replacement
    }

    #if os(macOS)
    func restoreLegacyKey(
        allowingInteraction: Bool,
        readKey: @Sendable (Bool) throws -> SymmetricKey? = LegacyVaultKeychain.loadKey
    ) throws -> Bool {
        if masterKey != nil { return true }
        guard touchIDKey == nil else { return false }
        let record = try recoveryRecord()
        guard let key = try readKey(allowingInteraction) else { return false }
        try restoreKey(key, verifying: record)
        return true
    }
    #endif

    private func recoveryRecord() throws -> URL {
        let record = try recoveryRecord(in: clipsDirectory, suffix: ".clip.enc")
            ?? recoveryRecord(in: mediaDirectory, suffix: ".media.enc")
        guard let record else { throw EncryptedVaultError.recoveryNeedsDownloadedPin }
        return record
    }

    private func restoreKey(_ key: SymmetricKey, verifying record: URL) throws {
        let ciphertext = try files.data(at: record)
        guard (try? VaultCrypto.open(ciphertext, using: key)) != nil else {
            throw EncryptedVaultError.wrongRecoveryKey
        }
        if touchIDKey == nil { try keyStore.saveKey(key) }
        masterKey = key
    }

    private static func isEncryptedFile(_ name: String, suffix: String) -> Bool {
        name.hasSuffix(suffix) || name.hasSuffix(suffix + ".icloud")
    }

    private func recoveryRecord(in directory: URL, suffix: String) throws -> URL? {
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        if let record = files.first(where: { $0.lastPathComponent.hasSuffix(suffix) }) {
            try? triggerUbiquitousDownloadIfNeeded(at: record)
            return record
        }
        for placeholder in files where placeholder.lastPathComponent.hasPrefix(".") && placeholder.lastPathComponent.hasSuffix(suffix + ".icloud") {
            let name = String(placeholder.lastPathComponent.dropFirst().dropLast(".icloud".count))
            try? triggerUbiquitousDownloadIfNeeded(at: directory.appendingPathComponent(name))
        }
        return nil
    }

    /// Encrypts raw media bytes with AES-256-GCM and stores them content-addressed by SHA-256.
    public func storeMedia(
        data: Data,
        originalURL: String,
        mimeType: String,
        kind: MediaKind = .image,
        altText: String? = nil,
        originalFilename: String? = nil
    ) throws -> ArchivedMedia {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let hash = VaultCrypto.sha256Hex(data)
        let filename = "\(hash).media.enc"
        let destination = mediaDirectory.appendingPathComponent(filename)
        if !fileManager.fileExists(atPath: destination.path) {
            let encrypted = try VaultCrypto.seal(data, using: masterKey)
            try files.write(encrypted, to: destination)
        }
        return ArchivedMedia(
            originalURL: originalURL,
            encryptedFilename: filename,
            mimeType: mimeType,
            kind: kind,
            byteSize: data.count,
            sha256: hash,
            altText: altText,
            filename: originalFilename
        )
    }

    public func loadMediaData(for media: ArchivedMedia) throws -> Data {
        try readMedia(media, requestDownload: true)
    }

    func residentMedia(_ media: ArchivedMedia) throws -> Data? {
        do { return try readMedia(media, requestDownload: false) }
        catch EncryptedVaultError.mediaNotFound { return nil }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private func readMedia(_ media: ArchivedMedia, requestDownload: Bool) throws -> Data {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        guard media.encryptedFilename == "\(media.sha256).media.enc", media.sha256.count == 64,
              media.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw EncryptedVaultError.mediaNotFound(media.encryptedFilename)
        }
        let fileURL = mediaDirectory.appendingPathComponent(media.encryptedFilename)
        do {
            if requestDownload {
                try triggerUbiquitousDownloadIfNeeded(at: fileURL)
            } else if (try? fileURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                .ubiquitousItemDownloadingStatus) == .notDownloaded {
                throw EncryptedVaultError.mediaNotFound(media.encryptedFilename)
            }
            guard fileManager.fileExists(atPath: fileURL.path) else {
                throw EncryptedVaultError.mediaNotFound(media.encryptedFilename)
            }
            return try VaultCrypto.open(files.data(at: fileURL), using: masterKey)
        } catch {
            guard locationKind == .iCloudDrive else { throw error }
            let local = offlineDirectory.appendingPathComponent("media").appendingPathComponent(media.encryptedFilename)
            guard let data = try? Data(contentsOf: local) else { throw error }
            return try VaultCrypto.open(data, using: masterKey)
        }
    }

    private var inkDirectory: URL { vaultURL.appendingPathComponent("ink", isDirectory: true) }
    private var inkCache: [UUID: InkEdit] = [:]

    func saveInk(_ edit: InkEdit) throws {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        try fileManager.createDirectory(at: inkDirectory, withIntermediateDirectories: true)
        let file = inkDirectory.appendingPathComponent(edit.id.uuidString + ".ink.enc")
        let encrypted = try VaultCrypto.seal(JSONEncoder().encode(edit), using: masterKey)
        try files.write(encrypted, to: file)
        inkCache[edit.id] = edit
    }

    func containsInkEdit(_ id: UUID) -> Bool {
        inkCache[id] != nil
    }

    func loadInk() throws -> [InkStroke] {
        InkEdit.visible(try scanInkEdits().edits)
    }

    func scanInkEdits() throws -> (edits: [InkEdit], downloadsPending: Bool) {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        guard fileManager.fileExists(atPath: inkDirectory.path) else { return ([], false) }
        var downloadsPending = false
        for url in try files.files(in: inkDirectory) {
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".ink.enc.icloud") {
                downloadsPending = true
                try? triggerUbiquitousDownloadIfNeeded(at: inkDirectory.appendingPathComponent(String(name.dropFirst().dropLast(7))))
                continue
            }
            guard name.hasSuffix(".ink.enc"), let id = UUID(uuidString: String(name.dropLast(8))),
                  inkCache[id] == nil else { continue }
            if (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .notDownloaded {
                downloadsPending = true
                try fileManager.startDownloadingUbiquitousItem(at: url)
                continue
            }
            let data = try VaultCrypto.open(files.data(at: url), using: masterKey)
            let edit = try JSONDecoder().decode(InkEdit.self, from: data)
            guard edit.id == id else { throw CocoaError(.fileReadCorruptFile) }
            inkCache[id] = edit
        }
        return (Array(inkCache.values), downloadsPending)
    }

    func searchHistory(at file: URL) throws -> [String] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        do {
            let encrypted = try Data(contentsOf: file)
            let stored = try decoder.decode([String].self, from: VaultCrypto.open(encrypted, using: masterKey))
            return Array(stored.prefix(3))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    func updateSearchHistory(_ submitted: String?, at file: URL) throws -> [String] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        guard let submitted else {
            do { try fileManager.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
            return []
        }
        let query = String(submitted.trimmingCharacters(in: .whitespacesAndNewlines).prefix(512))
        var history = try searchHistory(at: file)
        guard !query.isEmpty else { return history }
        history.removeAll { $0.compare(query, options: .caseInsensitive) == .orderedSame }
        history.insert(query, at: 0)
        history = Array(history.prefix(3))
        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try VaultCrypto.seal(encoder.encode(history), using: masterKey).write(to: file, options: .atomic)
        return history
    }

    func galleryOrders(at file: URL) throws -> [GalleryOrder] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        do {
            let data = try VaultCrypto.open(Data(contentsOf: file), using: masterKey)
            return try decoder.decode([GalleryOrder].self, from: data)
        } catch CocoaError.fileReadNoSuchFile { return [] }
    }

    func saveGalleryOrder(_ order: GalleryOrder, at file: URL) throws -> [GalleryOrder] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        var orders = try galleryOrders(at: file)
        orders.removeAll { $0.scope == order.scope }
        orders.append(order)
        try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try VaultCrypto.seal(encoder.encode(orders), using: masterKey).write(to: file, options: .atomic)
        return orders
    }

    private var searchesURL: URL { vaultURL.appendingPathComponent("searches.enc") }

    func savedSearches() throws -> [String:String] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        if fileManager.fileExists(atPath: vaultURL.appendingPathComponent(".searches.enc.icloud").path)
            || (try? searchesURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .notDownloaded {
            try? fileManager.startDownloadingUbiquitousItem(at: searchesURL)
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard fileManager.fileExists(atPath: searchesURL.path) else { return [:] }
        return try decoder.decode([String:String].self, from: VaultCrypto.open(files.data(at: searchesURL), using: masterKey))
    }

    func updateSearch(_ name: String, query: String?) throws -> [String:String] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        var result = try savedSearches()
        result[name] = query
        try files.write(VaultCrypto.seal(encoder.encode(result), using: masterKey), to: searchesURL)
        return result
    }

    private var tagsURL: URL { vaultURL.appendingPathComponent("tag-folders.enc") }

    func tagFolders() throws -> TagFolders {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        if fileManager.fileExists(atPath: vaultURL.appendingPathComponent(".tag-folders.enc.icloud").path)
            || (try? tagsURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .notDownloaded {
            try? fileManager.startDownloadingUbiquitousItem(at: tagsURL)
            throw CollectionChange.Failure.pending
        }
        guard fileManager.fileExists(atPath: tagsURL.path) else { return TagFolders() }
        return try decoder.decode(TagFolders.self, from: VaultCrypto.open(files.data(at: tagsURL), using: masterKey))
    }

    func editTagFolders(_ change: TagFolders.Change) throws -> TagFolders {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        var current = try tagFolders()
        try current.apply(change)
        try files.write(VaultCrypto.seal(encoder.encode(current), using: masterKey), to: tagsURL)
        return current
    }

    private var collectionURL: URL { vaultURL.appendingPathComponent("collections.enc") }

    func collectionOrder() throws -> [String] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        if fileManager.fileExists(atPath: vaultURL.appendingPathComponent(".collections.enc.icloud").path)
            || (try? collectionURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .notDownloaded {
            try? fileManager.startDownloadingUbiquitousItem(at: collectionURL)
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard fileManager.fileExists(atPath: collectionURL.path) else { return [] }
        return try decoder.decode([String].self, from: VaultCrypto.open(files.data(at: collectionURL), using: masterKey))
    }

    func saveCollectionOrder(_ names: [String]) throws -> [String] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let merged = CollectionTree.ordered(names + (try collectionOrder()))
        try files.write(VaultCrypto.seal(encoder.encode(merged), using: masterKey), to: collectionURL)
        return merged
    }

    func changeCollections(_ change: CollectionChange, selected: Set<String>) throws -> CollectionChange.Plan {
        guard masterKey != nil else { throw EncryptedVaultError.vaultLocked }
        let snapshot = try scanClips()
        guard !snapshot.downloadsPending else { throw CollectionChange.Failure.pending }
        let order = try collectionOrder()
        var plan = try change.plan(selected, paths: order + snapshot.clips.flatMap(\.paths))
        let layouts = try plan.changed.contains(where: { $0.key != $0.value })
            ? loadBoard().flatMap { plan.layoutChange(on: $0, clips: snapshot.clips) } : nil
        var edits = [PinEdit]()
        var originals = [Clip]()
        do {
            for original in snapshot.clips {
                var clip = original
                guard plan.update(&clip), plan.archive || clip.paths != original.paths else { continue }
                clip.updatedAt = Date()
                try saveClip(clip)
                originals.append(original)
                edits.append(PinEdit(before: original, after: clip))
            }
            if !plan.archive {
                guard try collectionOrder() == order else { throw CollectionChange.Failure.pending }
                try writeCollections(plan.order, layouts: layouts, redo: true)
            }
        } catch {
            for original in originals { try? saveClip(original) }
            throw error
        }
        plan.history = LibraryEdit(title: plan.archive ? "Archive Pins" : "Change Collections", pins: edits,
                                   folders: plan.archive ? nil : (order, plan.order), layouts: layouts)
        return plan
    }

    private func writeCollections(_ order: [String], layouts: LayoutChange?, redo: Bool) throws {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let data = try VaultCrypto.seal(encoder.encode(order), using: masterKey)
        guard let layouts else { return try files.write(data, to: collectionURL) }
        guard let original = try loadBoard() else { throw PinEdit.Conflict.changed }
        var board = original
        try layouts.apply(to: &board, redo: redo)
        try writeLayouts(board)
        do {
            try files.write(data, to: collectionURL)
        } catch {
            try writeLayouts(original)
            throw error
        }
    }

    private var boardURL: URL { vaultURL.appendingPathComponent("canvas.enc") }

    private var layoutsURL: URL { vaultURL.appendingPathComponent("collection-layouts.enc") }

    func loadBoard() throws -> PinBoard? {
        let main = try canvasData(at: boardURL)
        let local = try canvasData(at: layoutsURL)
        guard main != nil || local != nil else { return nil }
        var board = try main.map { try decoder.decode(PinBoard.self, from: $0) } ?? PinBoard()
        if let local {
            let layouts = try decoder.decode(PinBoard.Layouts.self, from: local)
            board.collectionLayouts = layouts.isEmpty ? nil : layouts
        }
        return board
    }

    private func canvasData(at url: URL) throws -> Data? {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let placeholder = vaultURL.appendingPathComponent("." + url.lastPathComponent + ".icloud")
        let state = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        if state == .downloaded { try? fileManager.startDownloadingUbiquitousItem(at: url) }
        let pending = state == .notDownloaded
        if pending || fileManager.fileExists(atPath: placeholder.path) {
            if pending { try fileManager.startDownloadingUbiquitousItem(at: url) }
            else { try triggerUbiquitousDownloadIfNeeded(at: url) }
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try VaultCrypto.open(files.data(at: url), using: masterKey)
    }

    // Merge only committed changes so filtering the library never drops hidden cards.
    @discardableResult
    func saveBoard(_ incoming: PinBoard, changed: Set<UUID>) throws -> PinBoard {
        try saveBoard(incoming, changes: ["": changed])
    }

    @discardableResult
    func saveBoard(_ incoming: PinBoard, changes: [String: Set<UUID>]) throws -> PinBoard {
        var board = try loadBoard() ?? incoming
        board.merge(incoming, changes: changes)
        board.resetViewport()
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        // Older clients rewrite canvas.enc when a pin arrives. Keep that file
        // backward-compatible and isolate collection edits from root writes.
        if changes[""] != nil || !fileManager.fileExists(atPath: boardURL.path) {
            let root = board.projected(into: nil)
            try files.write(VaultCrypto.seal(encoder.encode(root), using: masterKey), to: boardURL)
        }
        if changes.keys.contains(where: { !$0.isEmpty }) { try writeLayouts(board) }
        return board
    }

    private func writeLayouts(_ board: PinBoard) throws {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let data = try encoder.encode(board.collectionLayouts ?? [:])
        try files.write(VaultCrypto.seal(data, using: masterKey), to: layoutsURL)
    }

    public func saveClip(_ clip: Clip) throws {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let plaintext = try encoder.encode(clip)
        let encrypted = try VaultCrypto.seal(plaintext, using: masterKey)
        let destination = clipsDirectory.appendingPathComponent("\(clip.id.uuidString).clip.enc")
        try files.write(encrypted, to: destination)
    }

    func saveCapture(_ pin: Clip, companion: Clip?) throws {
        guard let companion else { try saveClip(pin); return }
        try insertTransferredPin(companion)
        do { try insertTransferredPin(pin) }
        catch {
            try? fileManager.removeItem(at: clipsDirectory.appendingPathComponent(companion.id.uuidString + ".clip.enc"))
            throw error
        }
    }

    func insertSamples(_ pins: [Clip]) throws {
        var written: [UUID] = []
        do {
            for pin in pins {
                try insertTransferredPin(pin)
                written.append(pin.id)
            }
        } catch {
            for id in written {
                try? fileManager.removeItem(at: clipsDirectory.appendingPathComponent(id.uuidString + ".clip.enc"))
            }
            throw error
        }
    }

    private func insertTransferredPin(_ pin: Clip) throws {
        guard let masterKey, !containsClip(id: pin.id) else { throw NoteIssue.conflict }
        let target = clipsDirectory.appendingPathComponent(pin.id.uuidString + ".clip.enc")
        let bytes = try encoder.encode(pin)
        let encrypted = try VaultCrypto.seal(bytes, using: masterKey)
        try encrypted.write(to: target, options: .withoutOverwriting)
        guard try VaultCrypto.open(files.data(at: target), using: masterKey) == bytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    struct BranchTransfer: Identifiable, Sendable {
        let id = UUID()
        let source: URL
        let roots: Set<String>
        let paths: [String]
        let pins: [Clip]

        func contains(_ path: String) -> Bool {
            roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        func projected(_ pin: Clip) throws -> Clip {
            let memberships = pin.paths.filter(contains)
            guard let first = memberships.first else { throw NoteIssue.conflict }
            var copy = pin
            copy.folder = first
            copy.additionalFolders = memberships.count > 1 ? Array(memberships.dropFirst()) : nil
            return copy
        }
    }

    func prepareBranch(_ roots: Set<String>) throws -> BranchTransfer {
        guard !roots.isEmpty, !roots.contains("") else { throw CollectionChange.Failure.invalid }
        let snapshot = try scanClips()
        guard !snapshot.downloadsPending else { throw CollectionChange.Failure.pending }
        func matches(_ path: String) -> Bool {
            roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        let order = try collectionOrder()
        let paths = CollectionTree.ordered(order + snapshot.clips.flatMap(\.paths)).filter(matches)
        guard roots.isSubset(of: Set(paths)) else { throw NoteIssue.conflict }
        let pins = snapshot.clips.filter { $0.trashedAt == nil && $0.paths.contains(where: matches) }
        return BranchTransfer(source: vaultURL, roots: roots, paths: paths, pins: pins)
    }

    func receiveBranch(_ branch: BranchTransfer) throws {
        guard branch.source != vaultURL else { throw NoteIssue.conflict }
        let existing = try collectionOrder()
        _ = try saveCollectionOrder(existing + branch.paths)
        guard Set(branch.paths).isSubset(of: Set(try collectionOrder())) else { throw NoteIssue.conflict }
    }

    // Retain a branch if another device added a pin or subcollection during the transfer.
    func finishMovingBranch(_ branch: BranchTransfer) throws -> Bool {
        guard let masterKey, branch.source == vaultURL else { throw NoteIssue.unavailable }
        let snapshot = try scanClips()
        guard !snapshot.downloadsPending,
              !snapshot.clips.contains(where: { $0.paths.contains(where: branch.contains) }) else { return false }
        let order = try collectionOrder()
        guard Set(order.filter(branch.contains)).isSubset(of: Set(branch.paths)) else { return false }
        try Task.checkCancellation()
        let remaining = order.filter { !branch.contains($0) }
        try files.write(VaultCrypto.seal(encoder.encode(remaining), using: masterKey), to: collectionURL)
        return true
    }

    func transfer(_ pin: Clip, to other: EncryptedVault, move: Bool, branch: BranchTransfer? = nil) async throws -> Clip? {
        if let branch, branch.source != vaultURL { throw NoteIssue.conflict }
        let output = try branch?.projected(pin) ?? pin
        guard other !== self, pin.trashedAt == nil, pin.archiveStatus != .partial,
              await other.isUnlocked, !(await other.containsClip(id: pin.id)) else { throw NoteIssue.conflict }
        for file in pin.storedMedia {
            try Task.checkCancellation()
            let bytes = try loadMediaData(for: file)
            let stored = try await other.storeMedia(data: bytes, originalURL: file.originalURL,
                mimeType: file.mimeType, kind: file.kind, altText: file.altText, originalFilename: file.filename)
            guard stored.sha256 == file.sha256, stored.encryptedFilename == file.encryptedFilename,
                  try await other.loadMediaData(for: stored) == bytes else { throw CocoaError(.fileReadCorruptFile) }
        }
        try Task.checkCancellation()
        try await other.insertTransferredPin(output)
        guard move else { return nil }
        try Task.checkCancellation()
        let expected = try encoder.encode(pin)
        return try editClip(id: pin.id) { current in
            let compare = JSONEncoder()
            compare.dateEncodingStrategy = .iso8601
            compare.outputFormatting = [.sortedKeys]
            guard try compare.encode(current) == expected else { throw NoteIssue.conflict }
            if let branch {
                current.removeMemberships(branch.roots)
                if !current.paths.isEmpty { return }
            }
            current.trashedAt = Date()
        }
    }

    func insertNote(_ note: Clip) throws {
        guard note.url == Clip.clipboardTextURL, !containsClip(id: note.id) else { throw NoteIssue.conflict }
        try saveClip(note)
    }

    func containsClip(id: UUID) -> Bool {
        let name = "\(id.uuidString).clip.enc"
        return fileManager.fileExists(atPath: clipsDirectory.appendingPathComponent(name).path)
            || fileManager.fileExists(atPath: clipsDirectory.appendingPathComponent(".\(name).icloud").path)
    }

    /// Updates a pin in place so asynchronous archive work cannot recreate a deleted pin.
    func editClip(id: UUID, _ edit: @Sendable (inout Clip) throws -> Void) throws -> Clip? {
        try recordedEdit(id: id, edit)?.after
    }

    func recordedEdit(id: UUID, _ edit: @Sendable (inout Clip) throws -> Void) throws -> PinEdit? {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let url = clipsDirectory.appendingPathComponent("\(id.uuidString).clip.enc")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let encrypted = try files.data(at: url)
        var clip = try decoder.decode(Clip.self, from: VaultCrypto.open(encrypted, using: masterKey))
        let before = clip
        try edit(&clip)
        clip.updatedAt = Date()
        let normalized = try decoder.decode(Clip.self, from: encoder.encode(clip))
        try saveClip(clip)
        return PinEdit(before: before, after: normalized)
    }

    func replay(_ edit: LibraryEdit, redo: Bool, requireActive: Bool = false) throws -> [Clip] {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        if let folders = edit.folders, try collectionOrder() != (redo ? folders.before : folders.after) {
            throw PinEdit.Conflict.changed
        }
        if let tags = edit.tags, try tagFolders() != (redo ? tags.before : tags.after) {
            throw PinEdit.Conflict.changed
        }
        var originals = [Clip](), replacements = [Clip]()
        for change in edit.pins {
            let file = clipsDirectory.appendingPathComponent("\(change.before.id.uuidString).clip.enc")
            let current = try decoder.decode(Clip.self, from: VaultCrypto.open(files.data(at: file), using: masterKey))
            if requireActive && (current.trashedAt != nil || current.isArchived) { throw PinEdit.Conflict.changed }
            if redo && edit.requireUnchangedOnRedo {
                var expected = change.before
                expected.updatedAt = current.updatedAt
                guard expected == current else { throw PinEdit.Conflict.changed }
            }
            var pin = try change.applying(to: current, redo: redo)
            if current.storedMedia != pin.storedMedia {
                let existing = Set(current.storedMedia.map(\.sha256))
                for media in pin.storedMedia where !existing.contains(media.sha256) {
                    _ = try loadMediaData(for: media)
                }
            }
            pin.updatedAt = Date()
            originals.append(current)
            replacements.append(pin)
        }
        var written = 0
        do {
            for pin in replacements { try saveClip(pin); written += 1 }
            if let folders = edit.folders {
                try writeCollections(redo ? folders.after : folders.before, layouts: edit.layouts, redo: redo)
            } else if let tags = edit.tags {
                try files.write(VaultCrypto.seal(encoder.encode(redo ? tags.after : tags.before), using: masterKey), to: tagsURL)
            }
        } catch {
            for pin in originals.prefix(written) { try? saveClip(pin) }
            throw error
        }
        return replacements
    }

    public func deleteClip(_ clip: Clip) throws {
        let clipFile = clipsDirectory.appendingPathComponent("\(clip.id.uuidString).clip.enc")
        if fileManager.fileExists(atPath: clipFile.path) {
            try fileManager.removeItem(at: clipFile)
        }
        // Only remove unreferenced media blobs.
        let remainingNames = try fileManager.contentsOfDirectory(atPath: clipsDirectory.path)
        guard !remainingNames.contains(where: { $0.hasSuffix(".clip.enc.icloud") }) else { return }
        let remaining = try scanClips()
        guard !remaining.downloadsPending else { return }
        let referenced = Set(remaining.clips.flatMap { $0.storedMedia.map(\.encryptedFilename) })
        for item in clip.storedMedia where !referenced.contains(item.encryptedFilename) {
            let mediaFile = mediaDirectory.appendingPathComponent(item.encryptedFilename)
            if fileManager.fileExists(atPath: mediaFile.path) {
                try? fileManager.removeItem(at: mediaFile)
            }
        }
    }

    /// Scans the encrypted vault directory (including triggering iCloud Drive downloads for `.icloud` stubs)
    /// and decrypts every clip into memory.
    public func loadAllClips() throws -> [Clip] {
        try scanClips().clips
    }

    func scanClips() throws -> (clips: [Clip], downloadsPending: Bool) {
        guard let masterKey else { throw EncryptedVaultError.vaultLocked }
        let contents = try files.files(in: clipsDirectory)

        var clips: [Clip] = []
        var downloadsPending = false
        for url in contents {
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".clip.enc.icloud") {
                downloadsPending = true
                let cloudURL = clipsDirectory.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
                try? triggerUbiquitousDownloadIfNeeded(at: cloudURL)
                if let cached = cachedClip(cloudURL.lastPathComponent) { clips.append(cached) }
                continue
            }
            guard !name.hasPrefix("."), name.hasSuffix(".clip.enc") else { continue }
            let state = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            if state == .downloaded {
                // A readable local revision may still be behind iCloud.
                downloadsPending = true
                try? fileManager.startDownloadingUbiquitousItem(at: url)
            }
            if state == .notDownloaded {
                downloadsPending = true
                try? fileManager.startDownloadingUbiquitousItem(at: url)
                if let cached = cachedClip(name) { clips.append(cached) }
                continue
            }
            let encrypted: Data
            do { encrypted = try files.data(at: url) }
            catch CocoaError.fileReadNoSuchFile { continue }
            let plaintext = try VaultCrypto.open(encrypted, using: masterKey)
            let clip = try decoder.decode(Clip.self, from: plaintext)
            clips.append(clip)
        }
        return (clips.sorted { $0.savedAt > $1.savedAt }, downloadsPending)
    }

    private func cachedClip(_ name: String) -> Clip? {
        guard locationKind == .iCloudDrive, let masterKey,
              let data = try? Data(contentsOf: offlineDirectory.appendingPathComponent("clips").appendingPathComponent(name)),
              let plain = try? VaultCrypto.open(data, using: masterKey) else { return nil }
        return try? decoder.decode(Clip.self, from: plain)
    }

    public func status(clipCount: Int, lastSyncedAt: Date?) -> VaultStatus {
        VaultStatus(
            vaultURL: vaultURL,
            locationKind: locationKind,
            clipCount: clipCount,
            hasPassphraseBackup: currentManifest().hasPassphraseSync,
            hasTouchIDKey: touchIDKey != nil && touchIDKey?.automatic != true,
            unlocksAutomatically: touchIDKey?.automatic == true,
            suggestRemembering: touchIDKey?.automatic == nil,
            lastSyncedAt: lastSyncedAt
        )
    }

    private func triggerUbiquitousDownloadIfNeeded(at url: URL) throws {
        if !fileManager.fileExists(atPath: url.path) {
            let placeholder = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).icloud")
            if fileManager.fileExists(atPath: placeholder.path) {
                do {
                    try fileManager.startDownloadingUbiquitousItem(at: url)
                } catch {
                    try fileManager.startDownloadingUbiquitousItem(at: placeholder)
                }
            }
        }
    }
}
