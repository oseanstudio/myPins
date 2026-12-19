// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension EncryptedVault {
    var offlineDirectory: URL {
        Self.appSupportDirectory().appendingPathComponent("Offline", isDirectory: true)
            .appendingPathComponent(VaultCrypto.sha256Hex(Data(vaultURL.standardizedFileURL.path.utf8)), isDirectory: true)
    }

    /// Mirror resident ciphertext without putting the vault actor behind a full folder copy.
    public func keepDownloaded() async throws -> Bool {
        guard locationKind == .iCloudDrive, isUnlocked else { return false }
        let root = vaultURL
        let target = offlineDirectory
        return try await Task.detached(priority: .utility) {
            try Self.mirror(from: root, to: target)
        }.value
    }

    static func mirror(from root: URL, to destination: URL) throws -> Bool {
        let fm = FileManager.default
        let access = VaultFileAccess(coordinated: true)
        var ready = true
        for (directory, suffix) in [("", ""), ("clips", ".clip.enc"), ("ink", ".ink.enc"), ("media", ".media.enc")] {
            let source = directory.isEmpty ? root : root.appendingPathComponent(directory, isDirectory: true)
            let local = directory.isEmpty ? destination : destination.appendingPathComponent(directory, isDirectory: true)
            if !fm.fileExists(atPath: source.path) {
                if directory != "ink" { ready = false }
                continue
            }
            guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw CocoaError(.fileReadNoPermission)
            }
            try fm.createDirectory(at: local, withIntermediateDirectories: true)
            var names = Set<String>()
            for item in try access.files(in: source) {
                let raw = item.lastPathComponent
                let placeholder = raw.hasPrefix(".") && raw.hasSuffix(".icloud")
                let name = placeholder ? String(raw.dropFirst().dropLast(7)) : raw
                guard directory.isEmpty ? ["vault-meta.json", "canvas.enc", "collection-layouts.enc", "collections.enc", "searches.enc", "tag-folders.enc"].contains(name) :
                        (!name.hasPrefix(".") && name.hasSuffix(suffix)) else { continue }
                names.insert(name)
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                    .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey])
                guard values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
                if placeholder || values.ubiquitousItemDownloadingStatus == .notDownloaded {
                    // Browsing requests pin metadata and visible attachments separately.
                    ready = false
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let target = local.appendingPathComponent(name)
                if let date = values.contentModificationDate,
                   let saved = try? target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                   saved.fileSize == values.fileSize, saved.contentModificationDate == date { continue }
                do {
                    let data = try access.data(at: item)
                    try data.write(to: target, options: .atomic)
                } catch CocoaError.fileReadNoSuchFile {
                    ready = false
                    continue
                }
                if let date = values.contentModificationDate {
                    try fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
                }
            }
            if directory.isEmpty && !names.contains("vault-meta.json") { ready = false }
            if ready && !directory.isEmpty {
                for url in try fm.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
                where url.lastPathComponent.hasSuffix(suffix) && !names.contains(url.lastPathComponent) {
                    try fm.removeItem(at: url)
                }
            }
        }
        return ready
    }
}
