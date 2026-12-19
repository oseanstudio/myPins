// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension EncryptedVault {
    var offlineDirectory: URL {
        Self.appSupportDirectory().appendingPathComponent("Offline", isDirectory: true)
            .appendingPathComponent(VaultCrypto.sha256Hex(Data(vaultURL.standardizedFileURL.path.utf8)), isDirectory: true)
    }

    /// Materialize Drive placeholders, then retain ciphertext in Application Support
    /// so evicting a downloaded iCloud file doesn't evict the app's copy.
    public func keepDownloaded() throws -> Bool {
        guard locationKind == .iCloudDrive, isUnlocked else { return false }
        return try Self.mirror(from: vaultURL, to: offlineDirectory)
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
                guard directory.isEmpty ? ["vault-meta.json", "canvas.enc"].contains(name) :
                        (!name.hasPrefix(".") && name.hasSuffix(suffix)) else { continue }
                names.insert(name)
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                    .fileSizeKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey])
                guard values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
                if placeholder || values.ubiquitousItemDownloadingStatus == .notDownloaded {
                    let url = source.appendingPathComponent(name)
                    do { try fm.startDownloadingUbiquitousItem(at: url) }
                    catch { try? fm.startDownloadingUbiquitousItem(at: item) }
                    ready = false
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let target = local.appendingPathComponent(name)
                if let date = values.contentModificationDate,
                   let saved = try? target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                   saved.fileSize == values.fileSize, saved.contentModificationDate == date { continue }
                let data = try access.data(at: item)
                try data.write(to: target, options: .atomic)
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
