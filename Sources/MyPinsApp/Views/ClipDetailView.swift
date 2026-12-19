// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct ClipDetailView: View {
    @ObservedObject var store: ClipStore
    let clip: Clip
    @State private var tagsText: String
    @State private var handleText: String
    @State private var notesText: String
    @State private var showFullArchiveText: Bool = false

    let onBack: () -> Void
    let onFilterByHandle: (String) -> Void

    init(
        store: ClipStore,
        clip: Clip,
        onBack: @escaping () -> Void,
        onFilterByHandle: @escaping (String) -> Void
    ) {
        self.store = store
        self.clip = clip
        self._tagsText = State(initialValue: clip.tags.joined(separator: ", "))
        self._handleText = State(initialValue: clip.uploaderHandle ?? "")
        self._notesText = State(initialValue: clip.notes)
        self.onBack = onBack
        self.onFilterByHandle = onFilterByHandle
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)

                Spacer()

                FolderButton(folders: store.folders, current: clip.folder) { folder in
                    Task { await store.moveClip(clip, toFolder: folder) }
                }

                Button {
                    Task { await store.toggleFavorite(clip) }
                } label: {
                    Image(systemName: clip.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(clip.isFavorite ? .red : .secondary)
                }
                .buttonStyle(.borderless)
                .help(clip.isFavorite ? "Remove from Favorites" : "Add to Favorites")

                Button {
                    Task { await store.toggleArchived(clip) }
                } label: {
                    Image(systemName: clip.isArchived ? "tray.and.arrow.up.fill" : "archivebox")
                }
                .buttonStyle(.borderless)
                .help(clip.isArchived ? "Unarchive" : "Archive")

                Button(role: .destructive) {
                    Task {
                        await store.editClip(id: clip.id) { $0.trashedAt = $0.trashedAt == nil ? Date() : nil }
                        onBack()
                    }
                } label: {
                    Image(systemName: clip.trashedAt == nil ? "trash" : "arrow.uturn.backward")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help(clip.trashedAt == nil ? "Move to Trash" : "Restore")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !clip.media.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(clip.media) { item in
                                ArchivedMediaDetailCard(store: store, pinID: clip.id, media: item)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        if let handle = clip.uploaderHandle {
                            Button {
                                onFilterByHandle(handle)
                            } label: {
                                Text(handle)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.15))
                                    .foregroundStyle(Color.accentColor)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        if let displayName = clip.uploaderDisplayName, !displayName.isEmpty {
                            Text(displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(clip.platform)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if clip.url != Clip.clipboardTextURL {
                        Text(clip.displayTitle)
                            .font(.title3.weight(.semibold))
                            .textSelection(.enabled)
                    }

                    if !clip.postText.isEmpty {
                        LinkedText(store.clips.first { $0.id == clip.id }?.postText ?? clip.postText)
                            .font(.body)
                            .textSelection(.enabled)
                    }

                    if ![Clip.clipboardImageURL, Clip.clipboardFileURL, Clip.clipboardTextURL].contains(clip.url) {
                        HStack(spacing: 8) {
                            if let url = URL(string: clip.url) {
                                Button {
                                    NSWorkspace.shared.open(url)
                                } label: {
                                    Label("Open Original", systemImage: "safari")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if let url = BasicClipsShortcut.webURL(for: clip) {
                                ShareLink("Share Link", item: url)
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(clip.url, forType: .string)
                            } label: {
                                Label("Copy Link", systemImage: "link")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    PinInfo(clip, store: store)
                    GroupBox("Metadata & Notes") {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("@username", text: $handleText)
                                .textFieldStyle(.roundedBorder)
                            TextField("Tags (comma-separated)", text: $tagsText)
                                .textFieldStyle(.roundedBorder)
                            TextField("Personal notes…", text: $notesText, axis: .vertical)
                                .lineLimit(2...5)
                                .textFieldStyle(.roundedBorder)

                            Button("Save Changes") {
                                Task { await saveEdits() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(4)
                    }

                    if clip.url != Clip.clipboardTextURL, !clip.rawExtractedText.isEmpty {
                        DisclosureGroup("Full Offline Text Snapshot", isExpanded: $showFullArchiveText) {
                            Text(clip.rawExtractedText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(.top, 4)
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
                .padding(12)
            }
        }
        .onChange(of: clip.uploaderHandle) { old, new in
            if handleText == (old ?? "") { handleText = new ?? "" }
        }
    }

    private func saveEdits() async {
        let handle = Clip.normalizeHandle(handleText)
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let notes = notesText
        let handleChanged = handle != clip.uploaderHandle
        await store.editClip(id: clip.id) { pin in
            if handleChanged { pin.uploaderHandle = handle }
            pin.tags = tags
            pin.notes = notes
        }
    }
}

private struct ArchivedMediaDetailCard: View {
    @ObservedObject var store: ClipStore
    let pinID: UUID
    let media: ArchivedMedia
    @State private var image: NSImage?
    @State private var fileURL: URL?
    @State private var retries = 0
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if media.kind == .audio || media.kind == .video || media.isPDF {
                if let fileURL {
                    if media.isPDF {
                        DocumentReader(url: fileURL)
                    } else {
                        PinPlayer(store: store, pinID: pinID, media: media, url: fileURL)
                    }
                } else if failed {
                    Button("Retry Attachment") { retries += 1 }
                } else { ProgressView() }
            } else {
                VaultMediaPreviewView(store: store, media: media, displayMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 140, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if media.kind == .image { ImageTools(store: store, pinID: pinID, media: media) }
            HStack {
                Text(media.filename ?? media.mimeType)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("• \(ByteCountFormatter.string(fromByteCount: Int64(media.byteSize), countStyle: .file))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                if media.kind == .image, let image {
                    ShareLink(
                        item: Image(nsImage: image),
                        preview: SharePreview("Pin Image", image: Image(nsImage: image))
                    ) {
                        Text("Share Image")
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("Copy Image") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else if let fileURL {
                    ShareLink("Share File", item: fileURL)
                        .font(.caption2)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                Button("Save Copy…") {
                    exportDecryptedMedia()
                }
                .font(.caption2)
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: media.sha256 + String(retries)) {
            failed = false
            if media.kind == .image {
                image = await store.loadDecryptedImage(for: media)
            } else {
                fileURL = await store.decryptedMediaTempURL(for: media)
                failed = fileURL == nil
            }
        }
    }

    private func exportDecryptedMedia() {
        Task {
            guard let data = try? await store.loadDecryptedMediaBytes(for: media) else { return }
            let panel = NSSavePanel()
            let ext: String
            switch media.mimeType.lowercased() {
            case "video/mp4": ext = "mp4"
            case "video/quicktime": ext = "mov"
            case "video/webm": ext = "webm"
            case "video/x-matroska": ext = "mkv"
            default:
                ext = media.mimeType.split(separator: "/").last.map(String.init) ?? "png"
            }
            panel.nameFieldStringValue = media.filename ?? "mypins-\(media.sha256.prefix(8)).\(ext)"
            if panel.runModal() == .OK, let dest = panel.url {
                try? data.write(to: dest)
            }
        }
    }
}
