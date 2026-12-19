// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation

/// Only a public key and a sealed reply travel through the shared folder.
public struct DeviceRequest: Identifiable, Sendable {
    private let key: Data
    private let date: Date
    private let folder: URL
    fileprivate static let files = VaultFileAccess(coordinated: true)
    fileprivate static let info = Data("org.mypins.device-approval.v1".utf8)
    public var id: String { VaultCrypto.sha256Hex(key) }
    public var fingerprint: String { String(id.prefix(10)).uppercased() }
    public var active: Bool { abs(date.timeIntervalSinceNow) < 900 }
    fileprivate var request: URL { folder.appendingPathComponent(id + ".request") }
    fileprivate var reply: URL { folder.appendingPathComponent(id + ".approval") }

    fileprivate init(_ key: Data, in folder: URL, date: Date) {
        self.key = key
        self.folder = folder
        self.date = date
    }

    public static func pending(in folder: URL) async throws -> [Self] {
        try files.files(in: folder).compactMap { url in
            if url.lastPathComponent.hasSuffix(".request.icloud") {
                let name = String(url.lastPathComponent.dropFirst().dropLast(7))
                try? FileManager.default.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(name))
                return nil
            }
            guard url.pathExtension == "request" else { return nil }
            if (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus == .notDownloaded {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                return nil
            }
            let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            guard attrs?.isRegularFile == true, attrs?.isSymbolicLink == false, attrs?.fileSize == 32,
                  let date = attrs?.contentModificationDate, abs(date.timeIntervalSinceNow) < 900,
                  let data = try? files.data(at: url), data.count == 32 else { return nil }
            let item = Self(data, in: folder, date: date)
            guard item.request.lastPathComponent == url.lastPathComponent,
                  !FileManager.default.fileExists(atPath: item.reply.path) else { return nil }
            return item
        }
    }

    public func approve(_ recovery: String) async throws {
        guard active, try Self.files.data(at: request) == key,
              let secret = Data(base64Encoded: recovery), secret.count == 32 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: Self.info)
        let sealed = try sender.seal(secret)
        try Self.files.write(sender.encapsulatedKey + sealed, to: reply)
    }

    public func finish() async {
        try? FileManager.default.removeItem(at: request)
        try? FileManager.default.removeItem(at: reply)
    }
}

public struct DevicePairing: Sendable {
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    public let request: DeviceRequest

    public init(in folder: URL) async throws {
        let data = privateKey.publicKey.rawRepresentation
        request = DeviceRequest(data, in: folder, date: Date())
        try DeviceRequest.files.write(data, to: request.request)
    }

    /// Mirror only the ephemeral public request over the paired-device channel.
    public func publishRequest(in directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where ["request","approval"].contains(url.pathExtension) && url.deletingPathExtension().lastPathComponent.count == 64 {
            try fm.removeItem(at: url)
        }
        try privateKey.publicKey.rawRepresentation.write(to: directory.appendingPathComponent(request.id + ".request"), options: .atomic)
    }

    public func approvedKey(mirror: URL? = nil, localOnly: Bool = false) async throws -> String? {
        guard request.active else { return nil }
        if let local = mirror?.appendingPathComponent(request.id + ".approval"),
           let data = try? Data(contentsOf: local), data.count == 80,
           let key = try? openReply(data) {
            try? FileManager.default.removeItem(at: local)
            return key
        }
        guard !localOnly else { return nil }
        // Enumerating the granted directory refreshes file-provider placeholders.
        _ = try? DeviceRequest.files.files(in: request.reply.deletingLastPathComponent())
        guard FileManager.default.fileExists(atPath: request.reply.path) else {
            if FileManager.default.fileExists(atPath: request.reply.deletingLastPathComponent()
                .appendingPathComponent("." + request.reply.lastPathComponent + ".icloud").path) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: request.reply)
            }
            return nil
        }
        return try openReply(DeviceRequest.files.data(at: request.reply))
    }

    private func openReply(_ data: Data) throws -> String {
        guard data.count == 80 else { throw CocoaError(.fileReadCorruptFile) }
        var receiver = try HPKE.Recipient(privateKey: privateKey, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                          info: DeviceRequest.info, encapsulatedKey: Data(data.prefix(32)))
        return try receiver.open(data.dropFirst(32)).base64EncodedString()
    }
}
