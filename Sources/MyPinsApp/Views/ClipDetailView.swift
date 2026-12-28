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

    @State private var expanded: ArchivedMedia?
    @State private var tools = false
    @AppStorage("showOpenPinInfo") private var openPinInfo = false
    let isCompact: Bool

    private var showsInfo: Bool { isCompact ? tools : openPinInfo }
    @State private var editing = false
    let onBack: () -> Void
    let onTrash: () -> Void
    let onFilterByHandle: (String) -> Void

    init(
        store: ClipStore,
        clip: Clip,
        isCompact: Bool,
        onBack: @escaping () -> Void,
        onTrash: @escaping () -> Void,
        onFilterByHandle: @escaping (String) -> Void
    ) {
        self.store = store
        self.clip = clip
        self.isCompact = isCompact
        self._tagsText = State(initialValue: clip.tags.joined(separator: ", "))
        self._handleText = State(initialValue: clip.uploaderHandle ?? "")
        self._notesText = State(initialValue: clip.notes)
        self.onBack = onBack
        self.onTrash = onTrash
        self.onFilterByHandle = onFilterByHandle
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)

                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.displayTitle).font(.headline).lineLimit(1).truncationMode(.tail)
                    if let media = clip.media.first {
                        Text(media.byteSize.formatted(.byteCount(style: .file)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)

                FolderButton(folders: store.folders, current: clip.folder, compact: true) { folder in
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

                DownloadButton(store: store, media: clip.media)
                    .buttonStyle(.borderless)
                    .fixedSize()
                if !isCompact {
                    Button { openPinInfo.toggle() } label: {
                        Label("Info", systemImage: openPinInfo ? "sidebar.right" : "info.circle")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(openPinInfo ? Color.accentColor : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .help("Details & Tools")
                }
                Menu {
                    if let url = BasicClipsShortcut.webURL(for: clip) {
                        Link("Open Original", destination: url)
                        Button("Copy Link", systemImage: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        }
                        ShareLink("Share Link", item: url)
                    }
                    RotationActions(store: store, pins: [clip])
                    Button("Edit Pin", systemImage: "pencil") { editing = true }
                    if isCompact { Toggle("Details & Tools", isOn: $tools) }
                    Divider()
                    Button(LocalizedStringKey(clip.isArchived ? "Unarchive" : "Archive"), systemImage: "archivebox") {
                        Task { await store.toggleArchived(clip) }
                    }
                    Button(role: .destructive) {
                        if clip.trashedAt == nil { onTrash() }
                        else { Task { await store.editClip(id: clip.id) { $0.trashedAt = nil }; onBack() } }
                    } label: {
                        Text(LocalizedStringKey(clip.trashedAt == nil ? "Move to Trash" : "Restore"))
                    }
                } label: { Label("More…", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if isCompact {
                pinContent
            } else {
                HSplitView {
                    pinContent.frame(minWidth: 300, maxWidth: .infinity)
                    if showsInfo {
                        ScrollView {
                            infoContent.padding(14)
                        }
                        .frame(minWidth: 270, idealWidth: 310, maxWidth: 460)
                        .background(.regularMaterial)
                        .accessibilityIdentifier("openPinInspector")
                    }
                }
            }
        }
        .expandedPictures($expanded, pin: clip, store: store)
        .sheet(isPresented: $editing) { PinEditor(store: store, pins: [clip]) }
        .onChange(of: clip.uploaderHandle) { old, new in
            if handleText == (old ?? "") { handleText = new ?? "" }
        }
        .onChange(of: clip.tags) { old, new in
            if tagsText == old.joined(separator: ", ") { tagsText = new.joined(separator: ", ") }
        }
        .onChange(of: clip.notes) { old, new in
            if notesText == old { notesText = new }
        }
    }

    private var pinContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !clip.media.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(clip.media) { item in
                            ArchivedMediaDetailCard(store: store, pinID: clip.id, media: item, tools: showsInfo, expanded: $expanded)
                        }
                    }
                }

                if !clip.postText.isEmpty && (clip.url == Clip.clipboardTextURL || clip.postText != clip.displayTitle) {
                    LinkedText(clip.postText)
                        .font(.body)
                        .textSelection(.enabled)
                }

                if (!isCompact || !tools), !clip.notes.isEmpty, clip.notes != clip.postText {
                    LinkedText(clip.notes)
                        .textSelection(.enabled)
                }
                if isCompact && tools { infoContent }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var infoContent: some View {
        VStack(alignment: .leading, spacing: 12) {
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
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func saveEdits() async {
        let handle = Clip.normalizeHandle(handleText)
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let notes = notesText
        let handleChanged = handle != clip.uploaderHandle
        let tagsChanged = tags != clip.tags
        let notesChanged = notes != clip.notes
        guard handleChanged || tagsChanged || notesChanged else { return }
        await store.editClip(id: clip.id) { pin in
            if handleChanged { pin.uploaderHandle = handle }
            if tagsChanged { pin.tags = tags }
            if notesChanged { pin.notes = notes }
        }
    }
}

private struct ArchivedMediaDetailCard: View {
    @ObservedObject var store: ClipStore
    let pinID: UUID
    let media: ArchivedMedia
    let tools: Bool
    @Binding var expanded: ArchivedMedia?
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
                        PinPlayer(store: store, pinID: pinID, media: media, url: fileURL, showsTools: tools)
                    }
                } else if failed {
                    Button("Retry Attachment") { retries += 1 }
                } else { ProgressView() }
            } else {
                VaultMediaPreviewView(store: store, media: media, displayMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 140, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onTapGesture { if media.kind == .image { expanded = media } }
            }

            if tools || (media.kind != .image && media.kind != .video) {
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
        }
        .padding(tools ? 8 : 0)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: media.sha256 + String(retries) + String(media.kind == .image && tools)) {
            failed = false
            if media.kind == .image {
                guard tools else { return }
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
