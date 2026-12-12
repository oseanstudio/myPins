// SPDX-License-Identifier: AGPL-3.0-or-later

#if os(macOS)
import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum LegacyVaultKeychain {
    private static let fileKeychainLock = NSLock()

    static func loadKey(allowingInteraction: Bool) throws -> SymmetricKey? {
        let context = LAContext()
        context.interactionNotAllowed = !allowingInteraction
        context.localizedReason = "Recover the saved myPins vault key."
        if let key = try readKey(synchronizable: true, context: context) {
            return key
        }

        return try fileKeychainLock.withLock {
            if allowingInteraction {
                return try readKey(synchronizable: false)
            }

            // The file-based Keychain does not honor the data-protection authentication context.
            var previous = DarwinBoolean(true)
            guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                return nil
            }
            defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
            return try readKey(synchronizable: false)
        }
    }

    private static func readKey(synchronizable: Bool, context: LAContext? = nil) throws -> SymmetricKey? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.mypins.vault.masterkey",
            kSecAttrAccount as String: "default",
            kSecAttrSynchronizable as String: synchronizable,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let context {
            query[kSecUseAuthenticationContext as String] = context
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecItemNotFound, errSecMissingEntitlement, errSecInteractionNotAllowed:
            return nil
        case errSecSuccess:
            guard let data = item as? Data, data.count == 32 else { throw VaultCryptoError.invalidKeyLength }
            return SymmetricKey(data: data)
        default:
            throw KeychainReadError(status: status)
        }
    }

    private struct KeychainReadError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            if status == errSecUserCanceled || status == errSecAuthFailed {
                return "macOS did not grant access to the saved myPins key."
            }
            return "Could not read the saved myPins key from Keychain."
        }
    }
}
#endif
