// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public enum CloudLibraryFolder {
    /// Work only within the directory granted by Files. Never search siblings.
    public static func resolve(in granted: URL) throws -> URL {
        let fm = FileManager.default
        let name = granted.lastPathComponent.lowercased()
        if name == "mypins" || hasManifest(granted) { return granted }
        let child = granted.appendingPathComponent("myPins", isDirectory: true)
        let drive = ["icloud drive", "com~apple~clouddocs", "iclouddrive"].contains(name)
        if !fm.fileExists(atPath: child.path) {
            guard drive else { throw EncryptedVaultError.missingVault }
            try fm.createDirectory(at: child, withIntermediateDirectories: false)
        }
        let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw EncryptedVaultError.missingVault
        }
        return child
    }

    public static func hasManifest(_ folder: URL) -> Bool {
        ["vault-meta.json", ".vault-meta.json.icloud"].contains {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }
}
