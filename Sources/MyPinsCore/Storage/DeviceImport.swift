// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension EncryptedVault {
    /// Send only a fresh, separately encrypted copy. The Mac vault key stays on the Mac.
    public func makePhoneSnapshot(for request: DeviceRequest, in folder: URL) async throws {
        let target = folder.appendingPathComponent(request.id + ".snapshot", isDirectory: true)
        let copy = try EncryptedVault(vaultURL: target, keyStore: MemoryKeyStore())
        try await copy.importDeviceLibrary(from: self)
        try await request.approve(copy.currentRecoveryKeyBase64())
    }

    public func receivePhoneSnapshot(_ pairing: DevicePairing, in folder: URL) async throws -> Bool {
        guard let code = try await pairing.approvedKey() else { return false }
        let target = folder.appendingPathComponent(pairing.request.id + ".snapshot", isDirectory: true)
        let key = try VaultCrypto.importKeyBase64(code)
        let source = try EncryptedVault(vaultURL: target,
            keyStore: MemoryKeyStore(initialKey: key), openExisting: true)
        try await importDeviceLibrary(from: source)
        return true
    }

    /// Copy device-only records into the chosen library under its own key.
    /// Keep the source intact, and never replace a cloud pin or a downloaded placement.
    public func importDeviceLibrary(from source: EncryptedVault) async throws {
        guard isUnlocked, await source.isUnlocked else { throw EncryptedVaultError.vaultLocked }
        guard source !== self else { return }
        let local = try await source.scanClips()
        guard !local.downloadsPending else { throw CocoaError(.fileReadNoSuchFile) }
        for clip in local.clips where !containsClip(id: clip.id) {
            for media in clip.media {
                let data = try await source.loadMediaData(for: media)
                guard VaultCrypto.sha256Hex(data) == media.sha256 else { throw CocoaError(.fileReadCorruptFile) }
                _ = try storeMedia(data: data, originalURL: media.originalURL, mimeType: media.mimeType, kind: media.kind)
            }
            if !containsClip(id: clip.id) { try saveClip(clip) }
        }
        if let layout = try await source.loadBoard() {
            let stored = try loadBoard() ?? PinBoard()
            let missing = Set(layout.placements.keys).subtracting(stored.placements.keys)
            if !missing.isEmpty { try saveBoard(layout, changed: missing) }
        }
        let strokes = try await source.loadInk()
        if !strokes.isEmpty {
            let existing = Set(try loadInk().map(\.id))
            let missing = strokes.filter { !existing.contains($0.id) }
            if !missing.isEmpty { try saveInk(InkEdit(added: missing, erased: [])) }
        }
    }
}
