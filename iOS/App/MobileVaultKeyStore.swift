// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import Foundation
import MyPinsCore
import Security

struct MobileVaultKeyStore: KeyStoreProtocol {
    let vaultURL: URL
    var local = false

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.mypins.ios.vault",
            kSecAttrAccount as String: local ? "on-device-library-v1" : VaultCrypto.sha256Hex(Data(vaultURL.standardizedFileURL.path.utf8))
        ]
    }

    func loadKey() throws -> SymmetricKey? {
        var fields = query
        fields[kSecReturnData as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, data.count == 32 else { throw VaultCryptoError.invalidKeyLength }
        return SymmetricKey(data: data)
    }

    func saveKey(_ key: SymmetricKey) throws {
        let data = key.withUnsafeBytes { Data($0) }
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var fields = query
            fields[kSecValueData as String] = data
            fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(fields as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func deleteKey() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "myPins could not access the saved vault key."
            ])
        }
    }
}
