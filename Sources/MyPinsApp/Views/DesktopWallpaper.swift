// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import ImageIO
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

struct DesktopWallpaper: View {
    let store: ClipStore
    let media: ArchivedMedia?
    let failure: (String) -> Void

    var body: some View {
        if let media, media.kind == .image, media.mimeType.lowercased() != "image/gif" && !media.mimeType.lowercased().hasPrefix("image/svg+xml") {
            Button("Set as Desktop Picture", systemImage: "macwindow") {
                let root = store.vaultStatus?.vaultURL
                Task {
                    do {
                        guard let root, store.isUnlocked else { throw CocoaError(.fileReadNoPermission) }
                        let bytes = try await store.loadDecryptedMediaBytes(for: media)
                        let prepared = try await Task.detached(priority: .userInitiated) {
                            try Self.prepareImage(bytes)
                        }.value
                        guard store.isUnlocked, store.vaultStatus?.vaultURL == root else {
                            throw CocoaError(.fileReadNoPermission)
                        }
                        try Self.apply(prepared)
                    } catch {
                        failure(error.localizedDescription)
                    }
                }
            }
        }
    }

    // Persist only the still image the owner selected. ImageIO applies orientation and strips source metadata.
    private nonisolated static func prepareImage(_ bytes: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 8192,
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.93] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return Data(referencing: data)
    }

    private static func apply(_ image: Data) throws {
        let workspace = NSWorkspace.shared
        let screens = NSScreen.screens
        let previous = screens.compactMap { screen in
            workspace.desktopImageURL(for: screen).map { url in
                (screen, url, workspace.desktopImageOptions(for: screen) ?? [:])
            }
        }
        guard !screens.isEmpty, previous.count == screens.count else { throw CocoaError(.fileReadUnknown) }

        let folder = URL.applicationSupportDirectory.appendingPathComponent("myPins", isDirectory: true)
            .appendingPathComponent("Desktop Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let picture = folder.appendingPathComponent(VaultCrypto.sha256Hex(image) + ".jpg")
        let needsCopy = !FileManager.default.fileExists(atPath: picture.path)
        if needsCopy { try image.write(to: picture, options: [.atomic]) }

        var changed = 0
        do {
            for screen in screens {
                try workspace.setDesktopImageURL(picture, for: screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                    .allowClipping: true,
                ])
                changed += 1
            }
        } catch {
            var restored = true
            for (screen, url, options) in previous.prefix(changed).reversed() {
                do { try workspace.setDesktopImageURL(url, for: screen, options: options) }
                catch { restored = false }
            }
            if restored, needsCopy { try? FileManager.default.removeItem(at: picture) }
            if !restored {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSLocalizedDescriptionKey: AppLanguage.text("One or more displays could not be restored.")
                ])
            }
            throw error
        }
    }
}
