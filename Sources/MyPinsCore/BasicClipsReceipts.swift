// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public struct BasicClipsDeliveryID: Hashable, Sendable {
    fileprivate let name: String

    public static func link(_ url: URL) -> Self {
        Self(name: "link-" + VaultCrypto.sha256Hex(Data(url.absoluteString.utf8)))
    }

    public static func image(_ digest: String) -> Self {
        Self(name: "image-" + VaultCrypto.sha256Hex(Data(digest.lowercased().utf8)))
    }

    public static func file(_ digest: String) -> Self {
        Self(name: "file-" + VaultCrypto.sha256Hex(Data(digest.lowercased().utf8)))
    }
}

/// Persists only content digests and outcomes. An in-flight record survives an interrupted
/// send so the app never silently retries a handoff that may already have saved a clip.
public actor BasicClipsReceipts {
    public enum State: String, Sendable {
        case inFlight
        case saved
        case handedOff
    }

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func state(for id: BasicClipsDeliveryID) throws -> State? {
        do {
            let data = try Data(contentsOf: path(for: id))
            return State(rawValue: String(decoding: data, as: UTF8.self)) ?? .inFlight
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    /// Returns false if a different app instance has already started or finished this item.
    public func begin(_ id: BasicClipsDeliveryID) throws -> Bool {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        do {
            try Data(State.inFlight.rawValue.utf8).write(to: path(for: id), options: .withoutOverwriting)
            return true
        } catch CocoaError.fileWriteFileExists {
            return false
        }
    }

    public func finish(_ id: BasicClipsDeliveryID, as state: State) throws {
        try Data(state.rawValue.utf8).write(to: path(for: id), options: .atomic)
    }

    public func releaseAfterFailure(_ id: BasicClipsDeliveryID) throws {
        try FileManager.default.removeItem(at: path(for: id))
    }

    private func path(for id: BasicClipsDeliveryID) -> URL {
        directory.appendingPathComponent(id.name)
    }
}
