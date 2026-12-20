// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

enum LinkAppearance: String, CaseIterable, Codable, Sendable {
    case snapshot = "Website Snapshot"
    case preview = "Preview Image"
    case title = "Title Only"
}

extension Clip {
    private static let sites = ["github.com":"GitHub", "pinterest.com":"Pinterest", "behance.net":"Behance",
                                "instagram.com":"Instagram", "x.com":"X", "twitter.com":"X",
                                "youtube.com":"YouTube", "youtu.be":"YouTube", "vimeo.com":"Vimeo",
                                "dribbble.com":"Dribbble", "reddit.com":"Reddit", "tiktok.com":"TikTok",
                                "artstation.com":"ArtStation", "tumblr.com":"Tumblr"]

    var siteName: String? {
        guard let host = WebSnapshot.link(self)?.host?.lowercased() else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return Self.sites[bare] ?? Self.sites.first { bare.hasSuffix("." + $0.key) }?.value ?? bare
    }

    var savedSnapshot: ArchivedMedia? {
        if let websiteSnapshot, websiteSnapshot.originalURL == url { return websiteSnapshot }
        return media.first { $0.filename == "Website.jpg" && $0.originalURL == url && $0.kind == .image }
    }

    func cardMedia(default style: LinkAppearance) -> ArchivedMedia? {
        let appearance = linkAppearance ?? style
        if siteName != nil {
            if appearance == .title { return nil }
            if appearance == .snapshot, let savedSnapshot { return savedSnapshot }
        }
        return media.first { $0.kind == .video && $0.coverSeconds != nil }
            ?? media.first { $0.kind == .image }
            ?? media.first { $0.kind == .video || $0.kind == .document }
            ?? savedSnapshot
    }

    func cardRatio(_ measured: CGFloat?) -> CGFloat {
        guard let siteName else { return measured ?? 1 }
        if siteName == "Instagram" { return min(1, measured ?? 1) }
        return 4.0 / 3.0
    }

    mutating func setSnapshot(_ value: ArchivedMedia, matching original: Clip, automatic: Bool = false, title pageTitle: String? = nil) throws {
        guard id == original.id, url == original.url, trashedAt == nil,
              websiteSnapshot == original.websiteSnapshot, linkAppearance == original.linkAppearance,
              value.originalURL == url, value.kind == .image else { throw PinEdit.Conflict.changed }
        websiteSnapshot = value
        if !automatic { linkAppearance = .snapshot }
        if title == original.title, title.isEmpty || title == url || title == URL(string: url)?.host,
           let text = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            title = String(text.prefix(512))
        }
    }
}

struct LinkAppearancePicker: View {
    @Binding var settings: Bool
    @AppStorage("linkAppearance") private var style = LinkAppearance.snapshot
    @AppStorage("linkSiteBadge") private var siteBadge = false

    var body: some View {
        Menu("Link Previews", systemImage: "link") {
            Picker("Show As", selection: $style) {
                ForEach(LinkAppearance.allCases, id: \.self) { option in
                    Text(LocalizedStringKey(option.rawValue)).tag(option)
                }
            }.pickerStyle(.inline)
            Toggle("Show Site Instead of Title", isOn: $siteBadge)
            Button("Website Snapshots", systemImage: "camera") { settings = true }
        }
    }
}

public struct LinkCardMenu: View {
    let clip: Clip
    let store: ClipStore
    @Binding var capture: Bool

    public init(clip: Clip, store: ClipStore, capture: Binding<Bool>) {
        self.clip = clip
        self.store = store
        _capture = capture
    }

    public var body: some View {
        if clip.siteName != nil {
            Menu("Show As", systemImage: "rectangle.on.rectangle") {
                Picker("Show As", selection: Binding<LinkAppearance?>(
                    get: { clip.linkAppearance },
                    set: { value in Task { await store.editClip(id: clip.id) { $0.linkAppearance = value } } }
                )) {
                    Text("Automatic").tag(Optional<LinkAppearance>.none)
                    ForEach(LinkAppearance.allCases, id: \.self) { option in
                        Text(LocalizedStringKey(option.rawValue)).tag(Optional(option))
                    }
                }.pickerStyle(.inline)
            }
            Button(LocalizedStringKey(clip.savedSnapshot == nil ? "Capture Website" : "Retake Snapshot"),
                   systemImage: "camera") { capture = true }
        }
    }
}

public extension View {
    func snapshotConfirmation(_ confirm: Binding<Bool>, clip: Clip, store: ClipStore) -> some View {
        confirmationDialog("Capture Website", isPresented: confirm, titleVisibility: .visible) {
            Button("Capture") { Task { _ = await store.snapshot(clip) } }
        } message: {
            Text("These sites will see a visit from this device. Previews use a private session with scripts disabled. Pages that require a login or scripts may look incomplete.")
        }
    }
}
