// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

struct OpenAttachment: View {
    let store: ClipStore
    let media: ArchivedMedia?
    let failure: (String) -> Void

    var body: some View {
        if let media, Self.canOpen(media) {
            Button("Open in Default App", systemImage: "arrow.up.right.square") {
                open(media, with: nil)
            }
            Button("Open With…", systemImage: "macwindow") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
                if panel.runModal() == .OK, let application = panel.url { open(media, with: application) }
            }
        }
    }

    private static func canOpen(_ media: ArchivedMedia) -> Bool {
        let suffix = media.filename.map { ($0 as NSString).pathExtension } ?? ""
        let declared = UTType(mimeType: media.mimeType)
        let extensionType = suffix.isEmpty ? nil : UTType(filenameExtension: suffix)
        guard let identified = extensionType ?? declared else { return false }
        let mediaTypes: [UTType] = [.image, .movie, .audio, .pdf]
        let plainText = identified.conforms(to: .plainText)
            && ["txt", "md", "markdown"].contains(suffix.lowercased())
        return plainText || mediaTypes.contains(where: identified.conforms(to:))
    }

    private func open(_ media: ArchivedMedia, with application: URL?) {
        let root = store.vaultStatus?.vaultURL
        Task {
            guard let root, let file = await store.decryptedMediaTempURL(for: media),
                  store.isUnlocked, store.vaultStatus?.vaultURL == root else {
                failure(AppLanguage.text("This file is currently unavailable."))
                return
            }
            let options = NSWorkspace.OpenConfiguration()
            options.promptsUserIfNeeded = false
            do {
                if let application {
                    _ = try await NSWorkspace.shared.open([file], withApplicationAt: application, configuration: options)
                } else {
                    _ = try await NSWorkspace.shared.open(file, configuration: options)
                }
            } catch {
                failure(error.localizedDescription)
            }
        }
    }
}
