// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct DownloadButton: View {
    let store: ClipStore
    let media: [ArchivedMedia]

    var body: some View {
        let items = PinDownload.originals(media)
        if items.count == 1, let item = items.first {
            action(item)
        } else if items.count > 1 {
            Menu("Save Media", systemImage: "arrow.down.to.line") {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    action(item, suffix: " \(index + 1)")
                }
            }
        }
    }

    private func action(_ item: ArchivedMedia, suffix: String = "") -> some View {
        let title = AppLanguage.text(item.kind == .video ? "Save Video" : "Save Image") + suffix
        return Button(title, systemImage: "arrow.down.to.line") {
            Task { @MainActor in
                do {
                    let data = try await store.loadDecryptedMediaBytes(for: item)
                    guard store.isUnlocked else { return }
                    let url = try await Task.detached(priority: .userInitiated) {
                        try PinDownload.save(data, media: item, to: .downloadsDirectory)
                    }.value
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
        }.help(title + " · " + FileManager.default.displayName(atPath: URL.downloadsDirectory.path))
    }
}
