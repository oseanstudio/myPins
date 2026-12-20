// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI
import MyPinsCore

@MainActor final class BrowserImport: ObservableObject {
    @Published var saved = 0
    @Published var failed = 0
    @Published var finished = false
    private var files = 0

    static func notice(_ message: String) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 54),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: Text(verbatim: message).padding())
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - panel.frame.width - 16, y: frame.maxY - 16))
        }
        panel.orderFrontRegardless()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            panel.close()
        }
    }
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
            if let pin = await store.savePost(rawURL: link.absoluteString, folder: destination, sourcePage: sourcePage) {
                saved += 1
                files += pin.media.count
            }
            else { failed += 1 }
        }
        guard store.isUnlocked, store.vaultStatus?.vaultURL == library else { return }
        finished = true
        current = "\(saved) pins saved · \(files) attached files"
        if saved == total {
            try? await Task.sleep(for: .seconds(2))
        } else {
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
                    .disabled(progress.stopped || progress.finished)
            }
        }.padding(20).frame(width: 360)
    }
}
