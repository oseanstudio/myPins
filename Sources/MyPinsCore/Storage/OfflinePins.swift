// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Darwin

// Modification times can be preserved by a file provider even when bytes change.
// Include both files' identities and change times, in memory only.
struct OfflineStamp: Hashable, Sendable {
    private struct Revision: Hashable, Sendable {
        let inode: UInt64
        let seconds: Int
        let nanos: Int
        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            inode = UInt64(info.st_ino)
            seconds = Int(info.st_ctimespec.tv_sec)
            nanos = Int(info.st_ctimespec.tv_nsec)
        }
    }
    private let path: String
    private let source: Revision
    private let copy: Revision
    init?(_ url: URL, _ target: URL) {
        guard let source = Revision(url), let copy = Revision(target) else { return nil }
        self.source = source
        self.copy = copy
        path = url.path
    }
}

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
        let previous = verifiedCopies
        let (ready, verified) = try await Task.detached(priority: .utility) {
            var verified = Set<OfflineStamp>()
            let ready = try Self.mirror(from: root, to: target, previous: previous, verified: &verified)
            return (ready, verified)
        }.value
        verifiedCopies = verified
        return ready
    }

    static func mirror(from root: URL, to destination: URL) throws -> Bool {
        var verified = Set<OfflineStamp>()
        return try mirror(from: root, to: destination, previous: [], verified: &verified)
    }

    static func mirror(from root: URL, to destination: URL, previous: Set<OfflineStamp>,
                       verified: inout Set<OfflineStamp>) throws -> Bool {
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
                if values.ubiquitousItemDownloadingStatus == .downloaded, directory != "media" {
                    ready = false
                    try? fm.startDownloadingUbiquitousItem(at: item)
                    if fm.fileExists(atPath: target.path) { continue }
                }
                if let date = values.contentModificationDate,
                   let saved = try? target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                   saved.fileSize == values.fileSize, saved.contentModificationDate == date {
                    // Media filenames are immutable. Check mutable metadata once per revision.
                    if directory == "media" { continue }
                    if let stamp = OfflineStamp(item, target) {
                        if previous.contains(stamp) {
                            verified.insert(stamp)
                            continue
                        }
                        if let localBytes = try? Data(contentsOf: target),
                           let cloudBytes = try? access.data(at: item), localBytes == cloudBytes {
                            verified.insert(stamp)
                            continue
                        }
                    }
                }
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
