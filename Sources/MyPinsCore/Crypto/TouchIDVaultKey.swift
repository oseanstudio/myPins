// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// A vault key wrapped for the Secure Enclave of the Mac that created it.
struct TouchIDVaultKey: Codable, Sendable {
    static let fileHeader = Data("MYPINS-TOUCHID-1\n".utf8)
    let enclaveKey: Data
    let ephemeralPublicKey: Data
    let sealedVaultKey: Data
    // Older envelopes always require user presence.
    var automatic: Bool? = nil

    static var isAvailable: Bool {
        guard SecureEnclave.isAvailable else { return false }
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }

    static func wrap(_ key: SymmetricKey) throws -> Self {
        try wrap(key, automatic: false)
    }

    static func wrap(_ key: SymmetricKey, automatic: Bool) throws -> Self {
        guard automatic ? SecureEnclave.isAvailable : isAvailable else { throw EncryptedVaultError.touchIDUnavailable }
        let flags: SecAccessControlCreateFlags = automatic ? [.privateKeyUsage] : [.privateKeyUsage, .userPresence]
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, nil
        ) else {
            throw VaultCryptoError.invalidEnvelope
        }
        let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let ephemeralKey = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeralKey.sharedSecretFromKeyAgreement(with: deviceKey.publicKey)
        return Self(
            enclaveKey: deviceKey.dataRepresentation,
            ephemeralPublicKey: ephemeralKey.publicKey.x963Representation,
            sealedVaultKey: try VaultCrypto.seal(key.withUnsafeBytes { Data($0) }, using: wrappingKey(secret)),
            automatic: automatic
        )
    }

    func unlock(localizedReason: String = "Unlock your myPins vault.") throws -> SymmetricKey {
        let context = LAContext()
        context.interactionNotAllowed = automatic == true
        context.localizedReason = localizedReason
        let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(
            dataRepresentation: enclaveKey, authenticationContext: context
        )
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublicKey)
        let secret = try deviceKey.sharedSecretFromKeyAgreement(with: peer)
        let raw = try VaultCrypto.open(sealedVaultKey, using: Self.wrappingKey(secret))
        guard raw.count == 32 else { throw VaultCryptoError.invalidKeyLength }
        return SymmetricKey(data: raw)
    }

    private static func wrappingKey(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(), sharedInfo: Data("myPins vault key wrapping v1".utf8), outputByteCount: 32
        )
    }
}
