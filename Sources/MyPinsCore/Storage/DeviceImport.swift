// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension EncryptedVault {
    /// Send only a fresh, separately encrypted copy. The Mac vault key stays on the Mac.
    @discardableResult
    public func makePhoneSnapshot(for request: DeviceRequest, in folder: URL) async throws -> Bool {
        let target = folder.appendingPathComponent(request.id + ".snapshot", isDirectory: true)
        let copy = try EncryptedVault(vaultURL: target, keyStore: MemoryKeyStore())
        let complete = try await copy.copyAvailableRecords(from: self, allowPartial: true)
        try await request.approve(copy.currentRecoveryKeyBase64())
        return complete
    }

    public func receivePhoneSnapshot(_ pairing: DevicePairing, in folder: URL) async throws -> Bool {
        guard let code = try await pairing.approvedKey() else { return false }
        let target = folder.appendingPathComponent(pairing.request.id + ".snapshot", isDirectory: true)
        let key = try VaultCrypto.importKeyBase64(code)
        let source = try EncryptedVault(vaultURL: target,
            keyStore: MemoryKeyStore(initialKey: key), openExisting: true)
        _ = try await copyAvailableRecords(from: source, allowPartial: true)
        return true
    }

    /// Copy device-only records into the chosen library under its own key.
    /// Keep the source intact, and never replace a cloud pin or a downloaded placement.
    public func importDeviceLibrary(from source: EncryptedVault) async throws {
        _ = try await copyAvailableRecords(from: source, allowPartial: false)
    }

    private func copyAvailableRecords(from source: EncryptedVault, allowPartial: Bool) async throws -> Bool {
        guard isUnlocked, await source.isUnlocked else { throw EncryptedVaultError.vaultLocked }
        guard source !== self else { return true }
        let local = try await source.scanClips()
        var complete = !local.downloadsPending
        guard complete || allowPartial else { throw CocoaError(.fileReadNoSuchFile) }
        for clip in local.clips {
            let exists = containsClip(id: clip.id)
            if exists && !allowPartial { continue }
            for media in clip.storedMedia {
                if exists, try residentMedia(media) != nil { continue }
                let data: Data
                if allowPartial {
                    guard let available = try await source.residentMedia(media) else {
                        complete = false
                        continue
                    }
                    data = available
                } else {
                    data = try await source.loadMediaData(for: media)
                }
                guard VaultCrypto.sha256Hex(data) == media.sha256 else { throw CocoaError(.fileReadCorruptFile) }
                _ = try storeMedia(data: data, originalURL: media.originalURL, mimeType: media.mimeType, kind: media.kind)
            }
            if !containsClip(id: clip.id) { try saveClip(clip) }
        }
        do {
            let incoming = try await source.collectionOrder()
            if !incoming.isEmpty {
                _ = try saveCollectionOrder(collectionOrder() + incoming)
            }
        } catch CocoaError.fileReadNoSuchFile where allowPartial {
            complete = false
        }
        do {
            let searches = try await source.savedSearches()
            if !searches.isEmpty {
                let existing = try savedSearches()
                for (key, value) in searches where existing[key] == nil {
                    _ = try updateSearch(key, query: value)
                }
            }
        } catch CocoaError.fileReadNoSuchFile where allowPartial {
            complete = false
        }
        let board: PinBoard?
        do { board = try await source.loadBoard() }
        catch CocoaError.fileReadNoSuchFile where allowPartial {
            complete = false
            board = nil
        }
        if let layout = board {
            let stored = try loadBoard() ?? PinBoard()
            let missing = Set(layout.placements.keys).subtracting(stored.placements.keys)
            var changes: [String: Set<UUID>] = missing.isEmpty ? [:] : ["": missing]
            for (path, positions) in layout.collectionLayouts ?? [:] {
                let additions = Set(positions.keys).subtracting((stored.collectionLayouts?[path] ?? [:]).keys)
                if !additions.isEmpty { changes[path] = additions }
            }
            if !changes.isEmpty { try saveBoard(layout, changes: changes) }
        }
        let ink = try await source.scanInkEdits()
        if ink.downloadsPending {
            guard allowPartial else { throw CocoaError(.fileReadNoSuchFile) }
            complete = false
        }
        _ = try scanInkEdits()
        for edit in ink.edits where !containsInkEdit(edit.id) {
            try saveInk(edit)
        }
        return complete
    }
}
