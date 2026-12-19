// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import Foundation
import MyPinsCore
import UniformTypeIdentifiers

@MainActor
final class MobileLibrary: ObservableObject {
    @Published private(set) var store: ClipStore?
    @Published private(set) var pendingCount = 0
    @Published private(set) var error: String?
    @Published private(set) var isConnecting = false
    private var isDraining = false
    @Published private(set) var isLocal = false
    private var restoring = false
    private var localURL: URL {
        EncryptedVault.defaultVaultLocation().0
    }
    private var importing = false
    private let importedKey = "myPinsInitialDeviceImport"
    private let bookmarkKey = "myPinsVaultFolder"
    private let pendingFolderKey = "myPinsPendingFolder"

    func restore() async {
        guard store == nil, !restoring, !isConnecting else { return }
        restoring = true
        defer { restoring = false }
        do {
            guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else {
                try await openLocal()
                return
            }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
            await connect(to: url, remember: stale)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func openLocal() async throws {
        let url = localURL
        let existing = FileManager.default.fileExists(atPath: url.appendingPathComponent("vault-meta.json").path)
        let newStore = try ClipStore(vaultURL: url, keyStore: MobileVaultKeyStore(vaultURL: url, local: true),
                                     openExistingVault: existing, keepIndexInMemory: true, searchResultLimit: .max)
        isLocal = true
        store = newStore
        error = nil
        await refresh()
    }

    func useLocal() async {
        guard !isConnecting, !isDraining, !importing else { return }
        do {
            try await openLocal()
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            UserDefaults.standard.removeObject(forKey: pendingFolderKey)
        } catch { self.error = error.localizedDescription }
    }

    func connect(to url: URL, remember: Bool = true) async {
        guard !isConnecting, !isDraining, !importing else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            guard url.startAccessingSecurityScopedResource() else {
                error = "Files couldn’t grant access. " + VaultFolderChoice.instructions
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                error = "Select the myPins folder itself, not a file inside it. " + VaultFolderChoice.instructions
                return
            }
            let folder = try CloudLibraryFolder.resolve(in: url)
            guard CloudLibraryFolder.hasManifest(folder) else {
                let pending = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(pending, forKey: pendingFolderKey)
                error = "Waiting for the Mac library in myPins. Open myPins on your Mac. This device will retry automatically."
                return
            }
            let newStore = try ClipStore(
                vaultURL: folder, keyStore: MobileVaultKeyStore(vaultURL: folder),
                openExistingVault: true, useSecurityScopedVault: true, grantedFolder: url,
                keepIndexInMemory: true, searchResultLimit: .max
            )
            if remember {
                let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            }
            UserDefaults.standard.removeObject(forKey: pendingFolderKey)
            isLocal = false
            store = newStore
            error = nil
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func unlock(with code: String) async {
        guard let store else { return }
        if await store.unlockWithRecoveryKey(code) {
            error = nil
            await refresh()
        } else {
            error = store.lastError
        }
    }

    func unlock(withPassphrase passphrase: String) async {
        guard let store else { return }
        if await store.unlockWithSyncPassphrase(passphrase) {
            error = nil
            await refresh()
        } else {
            error = store.lastError
        }
    }

    func save(text: String) async -> Bool {
        do {
            try IncomingPin.queue(text: text, in: IncomingPin.appInbox())
            await drainInbox()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func receive(_ url: URL) async {
        do {
            if url.isFileURL {
                try IncomingPin.queue(file: url, in: IncomingPin.appInbox())
                await drainInbox()
            } else if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
                _ = await save(text: url.absoluteString)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refresh() async {
        guard !importing else { return }
        if store == nil {
            await restore()
            return
        }
        if !isConnecting, let pending = UserDefaults.standard.data(forKey: pendingFolderKey) {
            do {
                var stale = false
                let folder = try URL(resolvingBookmarkData: pending, options: [.withoutUI], bookmarkDataIsStale: &stale)
                await connect(to: folder)
                if UserDefaults.standard.data(forKey: pendingFolderKey) == nil { return }
            } catch {
                self.error = error.localizedDescription
            }
        }
        await store?.refreshStateFromVault()
        if !isLocal, let store, store.isUnlocked,
           !UserDefaults.standard.bool(forKey: importedKey),
           FileManager.default.fileExists(atPath: localURL.appendingPathComponent("vault-meta.json").path) {
            importing = true
            defer { importing = false }
            do {
                let source = try EncryptedVault(vaultURL: localURL,
                    keyStore: MobileVaultKeyStore(vaultURL: localURL, local: true), openExisting: true)
                guard let destination = try await store.basicClipsArchive()?.vault else { return }
                try await destination.importDeviceLibrary(from: source)
                UserDefaults.standard.set(true, forKey: importedKey)
                await store.refreshStateFromVault()
                error = nil
            } catch {
                self.error = "Device pins are waiting to sync. " + error.localizedDescription
                return
            }
        }
        await drainInbox()
    }

    private func inboxes() throws -> [URL] {
        var directories = [try IncomingPin.appInbox()]
        if let shared = IncomingPin.sharedInbox { directories.append(shared) }
        return directories
    }

    private func updatePendingCount() throws {
        pendingCount = try inboxes().reduce(0) { try $0 + IncomingPin.pending(in: $1).count }
    }

    private func drainInbox() async {
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }
        do {
            try updatePendingCount()
            guard let store, store.isUnlocked, !store.isBusy, pendingCount > 0 else { return }
            for inbox in try inboxes() {
                for directory in try IncomingPin.pending(in: inbox) {
                    let pin = try IncomingPin.read(from: directory)
                    if !(await store.containsPin(withID: pin.id)) {
                        let attachment = try attachment(for: pin, in: directory)
                        guard await store.savePost(
                            rawURL: pin.text ?? Clip.clipboardFileURL, attachedFile: attachment,
                            archiveInBackground: true, pinID: pin.id
                        ) != nil else {
                            error = store.lastError ?? "The pin is queued and will retry when iCloud Drive is available."
                            return
                        }
                    }
                    try FileManager.default.removeItem(at: directory)
                    pendingCount = max(0, pendingCount - 1)
                }
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func attachment(for pin: IncomingPin, in directory: URL) throws -> PinAttachment? {
        guard let filename = pin.filename, let identifier = pin.typeIdentifier else { return nil }
        let type = UTType(identifier) ?? .data
        let kind: MediaKind = if type.conforms(to: .image) {
            .image
        } else if type.conforms(to: .movie) {
            .video
        } else if type.conforms(to: .audio) {
            .audio
        } else {
            .document
        }
        return PinAttachment(
            data: try Data(contentsOf: directory.appendingPathComponent("attachment")),
            mimeType: type.preferredMIMEType ?? "application/octet-stream", kind: kind, filename: filename
        )
    }
}
