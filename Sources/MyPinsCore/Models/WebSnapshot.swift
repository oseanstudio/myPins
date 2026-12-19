// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import WebKit

enum WebSnapshot {
    static func link(_ clip: Clip) -> URL? {
        guard clip.trashedAt == nil, !clip.url.hasPrefix("https://clipboard.local/"),
              let url = URL(string: clip.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, host.lowercased() != "clipboard.local",
              url.user == nil, url.password == nil else { return nil }
        if clip.media.contains(where: { $0.originalURL == clip.url && $0.filename != "Website.jpg" }),
           ["jpg","jpeg","png","gif","webp","avif","heic","svg","mp4","webm","mov","m4v","mp3","pdf"].contains(url.pathExtension.lowercased()) {
            return nil
        }
        return url
    }

    @MainActor static func capture(_ url: URL) async throws -> Data {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 825), configuration: config)
        defer { page.stopLoading() }
        page.load(URLRequest(url: url, timeoutInterval: 12))
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(250))
            if !page.isLoading && page.estimatedProgress >= 1 { break }
        }
        guard !page.isLoading, let final = page.url, ["http","https"].contains(final.scheme?.lowercased() ?? ""),
              page.estimatedProgress >= 1 else { throw URLError(.cannotLoadFromNetwork) }
        try await Task.sleep(for: .milliseconds(300))
        let options = WKSnapshotConfiguration()
        options.snapshotWidth = 1100
        let image = try await page.takeSnapshot(configuration: options)
        #if os(macOS)
        let data = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .jpeg, properties: [.compressionFactor: 0.86])
        #else
        let data = image.jpegData(compressionQuality: 0.86)
        #endif
        guard let data else { throw URLError(.cannotDecodeContentData) }
        return data
    }
}

struct SnapshotButton: View {
    @ObservedObject var store: ClipStore
    let pins: [Clip]
    @State private var confirm = false
    @State private var done = 0
    @State private var count = 0
    @State private var active: Task<Void, Never>?
    @State private var report = ""
    var body: some View {
        let candidates = pins.filter { WebSnapshot.link($0) != nil && (pins.count == 1 || $0.savedSnapshot == nil) }
        if let active {
            Button("Stop Snapshots (\(done)/\(count))") { active.cancel() }
                .onDisappear { active.cancel() }
        } else if !candidates.isEmpty {
            Button(candidates.count == 1 ? "Capture Website" : "Capture Missing Snapshots (\(candidates.count))",
                   systemImage: "camera") { confirm = true }
                .confirmationDialog("Visit \(candidates.count) website(s) to save previews?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Capture") {
                        count = candidates.count
                        done = 0
                        report = ""
                        active = Task {
                            var saved = 0
                            defer {
                                active = nil
                                report = "\(saved) saved, \(done - saved) skipped"
                            }
                            for pin in candidates {
                                guard store.isUnlocked, !Task.isCancelled else { break }
                                if await store.snapshot(pin) { saved += 1 }
                                done += 1
                            }
                        }
                    }
                } message: {
                    Text("These sites will see a visit from this device. Previews use a private session with scripts disabled. Pages that require a login or scripts may look incomplete.")
                }
        }
        if !report.isEmpty { Text(report).font(.caption) }
    }
}