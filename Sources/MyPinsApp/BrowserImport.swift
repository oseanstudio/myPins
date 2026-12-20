// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI
import MyPinsCore

@MainActor final class BrowserImport: ObservableObject {
    @Published var saved = 0
    @Published var failed = 0
    @Published var stopped = false
    @Published var current = ""
    let total: Int

    init(_ total: Int) { self.total = total }

    func run(_ links: [URL], into destination: String?, store: ClipStore, sourcePage: URL?) async {
        let library = store.vaultStatus?.vaultURL
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 144),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Saving to " + (destination ?? "Inbox")
        panel.contentView = NSHostingView(rootView: ImportStatus(progress: self))
        panel.center()
        panel.orderFront(nil)
        defer { panel.close() }
        for link in links {
            guard !stopped, !Task.isCancelled, store.isUnlocked, store.vaultStatus?.vaultURL == library else { break }
            current = link.host ?? "Web page"
            if await store.savePost(rawURL: link.absoluteString, folder: destination, sourcePage: sourcePage) != nil { saved += 1 }
            else { failed += 1 }
        }
        if saved != total {
            panel.orderOut(nil)
            let alert = NSAlert()
            alert.messageText = "\(saved) of \(total) pins saved"
            alert.informativeText = "\(failed) failed and \(total - saved - failed) skipped. Saved pins are still in your library."
            alert.runModal()
        }
    }
}

private struct ImportStatus: View {
    @ObservedObject var progress: BrowserImport
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(progress.current).lineLimit(1).truncationMode(.middle)
            ProgressView(value: Double(progress.saved + progress.failed), total: Double(progress.total))
            HStack {
                Text("\(progress.saved) saved · \(progress.failed) failed · \(progress.total) total").font(.caption)
                Spacer()
                Button(LocalizedStringKey(progress.stopped ? "Stopping…" : "Stop")) { progress.stopped = true }
                    .disabled(progress.stopped)
            }
        }.padding(20).frame(width: 360)
    }
}
