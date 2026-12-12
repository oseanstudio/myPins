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
    private var attemptedRestore = false
    private let bookmarkKey = "myPinsVaultFolder"

    func restore() async {
        guard !attemptedRestore else { return }
        attemptedRestore = true
        do {
            guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else {
                try updatePendingCount()
                return
            }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
            await connect(to: url, remember: stale)
        } catch {
            self.error = "Choose your myPins folder again to restore iCloud Drive access."
        }
    }

    func connect(to url: URL, remember: Bool = true) async {
        guard !isConnecting, !isDraining else { return }
        isConnecting = true
        defer { isConnecting = false }
        do {
            let newStore = try ClipStore(
                vaultURL: url, keyStore: MobileVaultKeyStore(vaultURL: url),
                openExistingVault: true, useSecurityScopedVault: true,
                keepIndexInMemory: true, searchResultLimit: .max
            )
            if remember {
                let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            }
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
        await store?.refreshStateFromVault()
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
