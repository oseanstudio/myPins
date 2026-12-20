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

    static func permits(_ url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false)?.lowercased(),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil || url.port == 80 || url.port == 443,
              host.contains("."), !host.hasSuffix("."), !host.contains(":"),
              let suffix = host.split(separator: ".").last, suffix.contains(where: { $0.isLetter }),
              !["localhost", "local", "internal", "lan", "home", "arpa", "onion"].contains(suffix),
              !suffix.hasPrefix("0x") else { return false }
        return true
    }

    static func pageURL(_ url: URL) -> URL? {
        guard permits(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if parts.scheme?.lowercased() == "http" {
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
        }
        return parts.url
    }

    // A completed WebKit navigation can still return an empty surface.
    static func hasContent(_ image: CGImage) -> Bool {
        guard let sample = CGContext(data: nil, width: 96, height: 72, bitsPerComponent: 8,
                                     bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let memory = sample.data else { return false }
        sample.interpolationQuality = .high
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 72))
        let bytes = memory.assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 4, to: 96 * 72 * 4, by: 4) {
            for channel in 0..<4 where abs(Int(bytes[i + channel]) - Int(bytes[channel])) > 3 {
                return true
            }
        }
        return false
    }

    static func eligible(_ pin: Clip, style: LinkAppearance) -> Bool {
        guard !pin.isArchived, pin.savedSnapshot == nil, (pin.linkAppearance ?? style) == .snapshot,
              let url = link(pin), permits(url),
              !["jpg","jpeg","png","gif","webp","avif","heic","svg","mp4","webm","mov","m4v","mp3","pdf","zip","dmg","ipa","m3u8","mpd"].contains(url.pathExtension.lowercased())
              else { return false }
        return true
    }

    @MainActor private final class Navigation: NSObject, WKNavigationDelegate {
        var failed = false
        var finished = false
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            let allow = action.targetFrame?.isMainFrame == true && action.request.url.map(WebSnapshot.permits) == true
            if !allow && action.targetFrame?.isMainFrame == true { failed = true }
            decisionHandler(allow ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
            let status = (response.response as? HTTPURLResponse)?.statusCode ?? 0
            let allow = response.isForMainFrame && response.canShowMIMEType && (200..<300).contains(status)
                && ["text/html", "application/xhtml+xml"].contains(response.response.mimeType ?? "")
            if !allow && response.isForMainFrame { failed = true }
            decisionHandler(allow ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed = true }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed = true }
    }

    @MainActor static func makePage() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        return WKWebView(frame: CGRect(x: 0, y: 0, width: 1100, height: 825), configuration: config)
    }

    @MainActor static func capture(_ url: URL) async throws -> (bytes: Data, title: String?) {
        guard let address = pageURL(url) else { throw URLError(.unsupportedURL) }
        let page = makePage()
        let navigation = Navigation()
        page.navigationDelegate = navigation
        defer { page.stopLoading() }
        page.load(URLRequest(url: address, timeoutInterval: 12))
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(250))
            if navigation.failed || navigation.finished { break }
        }
        try await Task.sleep(for: .milliseconds(300))
        guard navigation.finished, !navigation.failed, !page.isLoading,
              let final = page.url, permits(final) else { throw URLError(.cannotLoadFromNetwork) }
        return try await render(page)
    }

    @MainActor static func render(_ page: WKWebView) async throws -> (bytes: Data, title: String?) {
        let options = WKSnapshotConfiguration()
        options.snapshotWidth = 1100
        let image = try await page.takeSnapshot(configuration: options)
        #if os(macOS)
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil), hasContent(pixels) else {
            throw URLError(.cannotDecodeContentData)
        }
        let data = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .jpeg, properties: [.compressionFactor: 0.86])
        #else
        guard let pixels = image.cgImage, hasContent(pixels) else { throw URLError(.cannotDecodeContentData) }
        let data = image.jpegData(compressionQuality: 0.86)
        #endif
        guard let data else { throw URLError(.cannotDecodeContentData) }
        return (data, page.title)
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
// One worker per library. Repeated Infinity tiles never create parallel page loads.
@MainActor
final class SnapshotQueue: ObservableObject {
    struct Job: Hashable {
        let id: UUID
        let url: String
        init(_ clip: Clip) { id = clip.id; url = clip.url }
    }
    enum Outcome { case saved, skipped, retry }
    @Published private(set) var total = 0
    @Published private(set) var completed = 0
    @Published private(set) var saved = 0
    private var scheduled = Set<Job>()
    private var pending = [Job]()
    private var worker: Task<Void, Never>?
    private var generation = 0

    func reset() {
        generation += 1
        worker?.cancel()
        worker = nil
        pending.removeAll()
        scheduled.removeAll()
        total = 0
        completed = 0
        saved = 0
    }

    func enqueue(_ jobs: [Job], explicit: Bool = false,
                 run: @escaping @MainActor (Job) async -> Outcome) {
        if explicit && worker == nil { reset() }
        let additions = jobs.filter { scheduled.insert($0).inserted }
        guard !additions.isEmpty else { return }
        pending.append(contentsOf: additions.reversed())
        total += additions.count
        guard worker == nil else { return }
        let token = generation
        worker = Task { [weak self] in
            guard let self else { return }
            while generation == token, !Task.isCancelled, let job = pending.popLast() {
                var result = await run(job)
                if result == .retry && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    result = await run(job)
                }
                guard generation == token, !Task.isCancelled else { return }
                completed += 1
                if result == .saved { saved += 1 }
            }
            if generation == token { worker = nil }
        }
    }
}

struct SnapshotSettings: View {
    @ObservedObject var queue: SnapshotQueue
    let store: ClipStore
    @AppStorage("autoLinkSnapshots") private var automatic = false
    @State private var missing: [SnapshotQueue.Job]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Automatically Capture Links", isOn: $automatic)
                        .onChange(of: automatic) { _, enabled in
                            if !enabled { queue.reset() }
                        }
                    Text("Capture new and visible links shown as website snapshots.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("These sites will see a visit from this device. Previews use a private session with scripts disabled. Pages that require a login or scripts may look incomplete.")
                        .font(.callout)
                    if queue.total > 0 {
                        ProgressView(value: Double(queue.completed), total: Double(queue.total))
                        Text("\(queue.completed) / \(queue.total)").monospacedDigit()
                        Text("\(queue.saved) saved, \(queue.completed - queue.saved) skipped")
                    }
                    if queue.completed < queue.total {
                        Button("Stop Snapshots (\(queue.completed)/\(queue.total))") {
                            automatic = false
                            queue.reset()
                        }
                    } else if let missing {
                        if missing.isEmpty {
                            Label("No Missing Snapshots", systemImage: "checkmark.circle")
                        } else {
                            Button("Capture Missing Snapshots (\(missing.count))") {
                                store.startSnapshots(missing, explicit: true)
                            }
                        }
                    } else { ProgressView() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Link Previews")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: queue.completed == queue.total) {
            missing = nil
            guard queue.completed == queue.total else { return }
            let jobs = await store.missingSnapshots()
            if !Task.isCancelled { missing = jobs }
        }
        .onChange(of: store.isUnlocked) { _, unlocked in if !unlocked { dismiss() } }
        #if os(macOS)
        .frame(width: 440, height: 400)
        #endif
    }
}
