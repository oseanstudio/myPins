// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI
import UIKit

struct MobileUpdateButton: View {
    var onlyWhenAvailable = false
    @State private var latest: AppUpdateRelease?
    @State private var busy = false
    @State private var checked = false
    @State private var failure: String?
    @State private var installer: Installer?
    @State private var saved = false
    @Environment(\.openURL) private var openURL

    private struct Installer: Identifiable {
        let id: URL
    }

    private var title: String {
        if busy { return latest == nil ? "Checking…" : "Downloading…" }
        if latest != nil { return "Update" }
        return checked ? "Up to Date" : "Check for Updates"
    }

    var body: some View {
        Group {
            if onlyWhenAvailable && latest == nil {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            } else {
                updateControl
            }
        }
        .task { if !checked { await run(automatic: true) } }
    }

    private var updateControl: some View {
        Button { Task { await run() } } label: {
            if busy {
                ProgressView().controlSize(.small)
            } else if latest != nil {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
            } else {
                Image(systemName: checked ? "checkmark.circle" : "arrow.down.circle")
            }
        }
        .accessibilityLabel(title)
        .disabled(busy)
        .alert("Update unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
        .sheet(item: $installer) { item in
            ExportUpdate(url: item.id) { exported in
                installer = nil
                saved = exported
            }
            .ignoresSafeArea()
            .onDisappear { try? FileManager.default.removeItem(at: item.id.deletingLastPathComponent()) }
        }
        .alert("Update saved", isPresented: $saved) {
            Button("Open LiveContainer") {
                openURL(URL(string: "livecontainer://livecontainer-launch?bundle-name=ui")!)
            }
            Button("Later", role: .cancel) {}
        } message: {
            Text("In LiveContainer, tap +, select the saved IPA and replace myPins. Keep the existing data container.")
        }
    }

    private func run(automatic: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if let latest {
                guard !automatic else { return }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent("myPins-\(latest.version).ipa")
                do {
                    try await latest.download(to: file)
                    installer = Installer(id: file)
                } catch {
                    try? FileManager.default.removeItem(at: dir)
                    throw error
                }
            } else {
                guard let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                      let current = AppVersion(raw) else { throw AppUpdateError.invalidRelease }
                let release = try await AppUpdateRelease.latestMobile()
                latest = release.version > current ? release : nil
                checked = true
            }
        } catch {
            checked = false
            if !automatic { failure = error.localizedDescription }
        }
    }
}

private struct ExportUpdate: UIViewControllerRepresentable {
    let url: URL
    let finish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: (Bool) -> Void
        init(_ finish: @escaping (Bool) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(!urls.isEmpty)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
    }
}
