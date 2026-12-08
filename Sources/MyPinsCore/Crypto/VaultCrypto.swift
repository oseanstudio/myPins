// SPDX-License-Identifier: AGPL-3.0-or-later

import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security

public enum VaultCryptoError: Error, LocalizedError {
    case invalidEnvelope
    case unsupportedVersion(UInt8)
    case keyDerivationFailed
    case keychainFailure(OSStatus)
    case invalidKeyLength
    case invalidRecoveryKey

    public var errorDescription: String? {
        switch self {
        case .invalidEnvelope:
            return "Encrypted blob header is invalid or corrupted."
        case .unsupportedVersion(let version):
            return "Unsupported encryption format version: \(version)."
        case .keyDerivationFailed:
            return "Failed to derive encryption key from passphrase."
        case .keychainFailure(let status):
            return "Keychain operation failed with status \(status)."
        case .invalidKeyLength:
            return "Master encryption key must be 256 bits (32 bytes)."
        case .invalidRecoveryKey:
            return "Recovery key is malformed or wrong length."
        }
    }
}

/// Client-side End-to-End Encryption primitives for myPins.
/// All clip metadata, full-text archives, and downloaded media are encrypted with AES-256-GCM
/// before touching iCloud Drive.
public enum VaultCrypto {
    private static let magicHeader = Data("MYPINS".utf8) // 6 bytes
    private static let formatVersion: UInt8 = 1

    public static func generateMasterKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    public static func exportKeyBase64(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    public static func importKeyBase64(_ base64: String) throws -> SymmetricKey {
        let cleaned = base64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: cleaned), data.count == 32 else {
            throw VaultCryptoError.invalidRecoveryKey
        }
        return SymmetricKey(data: data)
    }

    public static func seal(_ plaintext: Data, using key: SymmetricKey) throws -> Data {
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw VaultCryptoError.invalidEnvelope
        }
        var envelope = Data(capacity: magicHeader.count + 1 + combined.count)
        envelope.append(magicHeader)
        envelope.append(formatVersion)
        envelope.append(combined)
        return envelope
    }

    public static func open(_ envelope: Data, using key: SymmetricKey) throws -> Data {
        let headerLength = magicHeader.count + 1
        guard envelope.count > headerLength else {
            throw VaultCryptoError.invalidEnvelope
        }
        let prefix = envelope.prefix(magicHeader.count)
        guard prefix == magicHeader else {
            throw VaultCryptoError.invalidEnvelope
        }
        let version = envelope[envelope.startIndex + magicHeader.count]
        guard version == formatVersion else {
            throw VaultCryptoError.unsupportedVersion(version)
        }
        let combined = envelope.dropFirst(headerLength)
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key)
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func randomSalt(count: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    /// Derives a 256-bit wrapping key from a user passphrase using PBKDF2-HMAC-SHA256.
    public static func deriveWrappingKey(passphrase: String, salt: Data, iterations: UInt32 = 300_000) throws -> SymmetricKey {
        let passwordData = Data(passphrase.utf8)
        var derived = Data(repeating: 0, count: 32)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBytes.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw VaultCryptoError.keyDerivationFailed
        }
        return SymmetricKey(data: derived)
    }
}

public protocol KeyStoreProtocol: Sendable {
    func loadKey() throws -> SymmetricKey?
    func saveKey(_ key: SymmetricKey) throws
    func deleteKey() throws
}

/// Reads the item written by older versions, only during user-initiated recovery.
struct LegacyVaultKeychain {
    private let service: String
    private let account: String

    init(service: String = "org.mypins.vault.masterkey", account: String = "default") {
        self.service = service
        self.account = account
    }

    func loadKey() async throws -> SymmetricKey? {
        let context = LAContext()
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Restore the vault key saved on this Mac.")
        else { return nil }

        if let synced = try queryKey(synchronizable: true, context: context) {
            return synced
        }
        return try queryKey(synchronizable: false, context: context)
    }

    private func queryKey(synchronizable: Bool, context: LAContext) throws -> SymmetricKey? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: synchronizable ? kCFBooleanTrue! : kCFBooleanFalse!,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        // The older file-based Keychain uses its own macOS authorization dialog.
        if synchronizable {
            query[kSecUseAuthenticationContext as String] = context
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound || status == errSecMissingEntitlement {
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
            throw VaultCryptoError.keychainFailure(status)
        }
        return SymmetricKey(data: data)
    }
}

/// Keeps each vault's key in the local app support directory, outside the vault itself.
struct LocalVaultKeyStore: KeyStoreProtocol {
    let directory: URL
    let vaultURL: URL

    private var keyURL: URL {
        let path = vaultURL.standardizedFileURL.resolvingSymlinksInPath().path
        let name = VaultCrypto.sha256Hex(Data(path.utf8))
        return directory.appendingPathComponent(name + ".key")
    }

    func loadKey() throws -> SymmetricKey? {
        do {
            let data = try Data(contentsOf: keyURL)
            guard data.count == 32 else { throw VaultCryptoError.invalidKeyLength }
            return SymmetricKey(data: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func saveKey(_ key: SymmetricKey) throws {
        let raw = key.withUnsafeBytes { Data($0) }
        guard raw.count == 32 else { throw VaultCryptoError.invalidKeyLength }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = keyURL
        try raw.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func deleteKey() throws {
        do {
            try FileManager.default.removeItem(at: keyURL)
        } catch CocoaError.fileNoSuchFile {}
    }
}

/// In-memory key store useful for unit tests and ephemeral sessions.
public final class MemoryKeyStore: KeyStoreProtocol, @unchecked Sendable {
    private var key: SymmetricKey?
    private let lock = NSLock()

    public init(initialKey: SymmetricKey? = nil) {
        self.key = initialKey
    }

    public func loadKey() throws -> SymmetricKey? {
        lock.withLock { key }
    }

    public func saveKey(_ key: SymmetricKey) throws {
        lock.withLock { self.key = key }
    }

    public func deleteKey() throws {
        lock.withLock { self.key = nil }
    }
}
