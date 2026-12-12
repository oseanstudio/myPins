// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Keeps Files permission valid for as long as the vault has work in flight.
final class VaultFolderScope: Sendable {
    let url: URL

    init(_ url: URL) throws {
        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        self.url = url
    }

    deinit { url.stopAccessingSecurityScopedResource() }
}

struct VaultFileAccess: Sendable {
    let coordinated: Bool

    func files(in directory: URL) throws -> [URL] {
        try read(directory) {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey])
        }
    }

    func data(at url: URL) throws -> Data {
        try read(url) { try Data(contentsOf: $0) }
    }

    func write(_ data: Data, to url: URL) throws {
        guard coordinated else { return try data.write(to: url, options: .atomic) }
        var coordinationError: NSError?
        var outcome: Result<Void, any Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { target in
            outcome = Result { try data.write(to: target, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw CocoaError(.fileWriteUnknown) }
        try outcome.get()
    }

    private func read<T>(_ url: URL, access: (URL) throws -> T) throws -> T {
        guard coordinated else { return try access(url) }
        var coordinationError: NSError?
        var outcome: Result<T, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
            outcome = Result { try access(target) }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw CocoaError(.fileReadUnknown) }
        return try outcome.get()
    }
}
