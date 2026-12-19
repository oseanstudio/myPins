// SPDX-License-Identifier: AGPL-3.0-or-later

import AVKit
import MyPinsCore
import QuickLook
import SwiftUI

struct MobilePinsView: View {
    @ObservedObject var library: MobileLibrary
    @ObservedObject var store: ClipStore
    let chooseFolder: () -> Void
    @AppStorage("mobileGalleryMode") private var mode = GalleryViewMode.masonry
    @AppStorage("mobileThumbnailSize") private var thumbnailSize = 145.0
    @AppStorage("mobileCanvas") private var canvas = false
    @AppStorage("galleryRadius") private var radius = 10.0
    @State private var references = false
    @State private var showsComposer = false

    var body: some View {
        if store.isUnlocked {
            pins
        } else if store.vaultStatus != nil || store.lastError != nil {
            MobileUnlockView(library: library, store: store, chooseFolder: chooseFolder)
        } else {
            ProgressView("Opening library…")
        }
    }

    private var pins: some View {
        VStack(spacing: 0) {
            if canvas {
                MobileCanvas(store: store)
            } else {
                CollectionBar(store: store)
                GalleryControls(mode: $mode, size: $thumbnailSize)
                if mode == .list {
                    list
                } else {
                    PinGallery(store: store, mode: mode, size: thumbnailSize) { clip, thumbnail in
                        NavigationLink(value: clip.id) {
                            VStack(spacing: 0) {
                                thumbnail
                                HStack {
                                    Text(clip.displayTitle).font(.subheadline).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if clip.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                                }
                                .padding(.horizontal, 8).frame(height: 36)
                            }
                            .background(.quaternary.opacity(0.4))
                            .clipShape(.rect(cornerRadius: radius))
                        }
                        .buttonStyle(.plain)
                        .mobileCollectionActions(clip, store: store)
                    }
                }
            }
        }
        .overlay {
            if !canvas && store.clips.isEmpty {
                if store.searchQuery.isEmpty, store.selectedFolder == nil, store.selectedFilter == .all {
                    ContentUnavailableView {
                        Label("No Pins Yet", systemImage: "pin")
                    } description: {
                        Text(library.isLocal ? "Your pins are saved on this device." : "Your pins sync with iCloud.")
                    } actions: {
                        Button("Add a Pin", systemImage: "plus") { showsComposer = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView("No Matching Pins", systemImage: "magnifyingglass")
                }
            }
        }
        .searchable(text: $store.searchQuery, prompt: "Search pins")
        .task(id: store.searchQuery) {
            do {
                try await Task.sleep(for: .milliseconds(150))
                try await store.reloadSearchResults()
            } catch is CancellationError {
                return
            } catch {
                await library.refresh()
            }
        }
        .refreshable { await library.refresh() }
        .navigationDestination(for: UUID.self) { id in
            if let clip = store.clips.first(where: { $0.id == id }) {
                MobilePinDetail(clip: clip, store: store)
            } else {
                ContentUnavailableView("Pin Unavailable", systemImage: "pin.slash")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(canvas ? "Library" : "Canvas", systemImage: canvas ? "square.grid.2x2" : "rectangle.on.rectangle.angled") {
                    canvas.toggle()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                filters
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add Pin", systemImage: "plus") { showsComposer = true }
            }
        }
        .onChange(of: store.selectedFolder) { _, _ in reload() }
        .onChange(of: store.selectedFilter) { _, _ in reload() }
        .sheet(isPresented: $references) {
            ReferenceBrowser(store: store) { choosing, selected in
                VaultDirectoryPicker(requested: choosing, selected: selected)
            }
        }
        .sheet(isPresented: $showsComposer) { MobilePinComposer(library: library, folder: store.selectedFolder) }
    }

    private var list: some View {
        List(store.clips) { clip in
            NavigationLink(value: clip.id) {
                HStack(spacing: 12) {
                    Image(systemName: symbol(for: clip))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(.tint.opacity(0.12), in: .rect(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.displayTitle).font(.body.weight(.medium)).lineLimit(2)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                if let folder = clip.folder {
                                    Label(folder, systemImage: "folder").lineLimit(1)
                                }
                                Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                            }
                            Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    if clip.isFavorite {
                        Spacer(minLength: 4)
                        Image(systemName: "heart.fill").foregroundStyle(.pink)
                            .accessibilityLabel("Favorite")
                    }
                }
                .padding(.vertical, 3)
            }
            .mobileCollectionActions(clip, store: store)
            .draggable(CollectionDrag.pin(clip.id))
        }
        .listStyle(.plain)
    }

    private var filters: some View {
        Menu("Filter Pins", systemImage: "line.3.horizontal.decrease.circle") {
            Button("Connected Folders", systemImage: "folder.badge.gearshape") { references = true }
            Picker("Show", selection: $store.selectedFilter) {
                ForEach(ClipFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
            }
            if !store.folders.isEmpty {
                Picker("Folder", selection: $store.selectedFolder) {
                    Text("All Folders").tag(nil as String?)
                    ForEach(store.folders, id: \.self) { folder in Text(folder).tag(folder as String?) }
                }
            }
        }
    }

    private func reload() {
        Task { try? await store.reloadSearchResults() }
    }

    private func symbol(for clip: Clip) -> String {
        switch clip.media.first?.kind {
        case .image: "photo"
        case .video: "play.rectangle"
        case .audio: "waveform"
        case .document: "doc"
        case nil: clip.url == Clip.clipboardTextURL ? "text.alignleft" : "link"
        }
    }
}

private struct MobileUnlockView: View {
    @ObservedObject var library: MobileLibrary
    @ObservedObject var store: ClipStore
    let chooseFolder: () -> Void
    @State private var fingerprint: String?
    @State private var pairingError: String?

    private func pair() async {
        guard !library.isLocal, let folder = store.vaultStatus?.vaultURL else { return }
        while !Task.isCancelled && !store.isUnlocked {
            do {
                let session = try await DevicePairing(in: folder)
                #if LIVECONTAINER
                try? session.publishRequest(in: URL.applicationSupportDirectory.appendingPathComponent("myPinsCloudPair"))
                #endif
                fingerprint = session.request.fingerprint
                pairingError = nil
                do {
                    while !Task.isCancelled && session.request.active && !store.isUnlocked {
                        try await Task.sleep(for: .seconds(3))
                        if let value = try await session.approvedKey() {
                            guard !Task.isCancelled, library.store === store else { break }
                            await library.unlock(with: value)
                            break
                        }
                    }
                } catch {
                    await session.request.finish()
                    throw error
                }
                await session.request.finish()
            } catch {
                if Task.isCancelled { return }
                fingerprint = nil
                pairingError = "Waiting for iCloud Drive. " + error.localizedDescription
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    var body: some View {
        Form {
            if !library.isLocal {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting to your Mac…")
                    }
                    Text("Keep myPins open on both devices. Your paired Mac can connect automatically.")
                    if let fingerprint {
                        DisclosureGroup("Approve from another Mac") {
                            Text("In the Mac menu bar, click myPins and approve the device matching this identifier.")
                            Text(fingerprint).monospaced().textSelection(.enabled)
                        }
                    }
                    if let pairingError { Text(pairingError).foregroundStyle(.secondary) }
                }
                .task(id: store.vaultStatus?.vaultURL) { await pair() }
            } else {
                Text("Your on-device library is locked. Unlock your iPhone and reopen myPins.")
            }
            Button("Choose Another Folder", action: chooseFolder)
            if !library.isLocal {
                Button("Use On-Device Library") { Task { await library.useLocal() } }
            }
            if let error = store.lastError, library.error == nil {
                Text(error).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MobilePinComposer: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: MobileLibrary
    @State private var text = ""
    @State private var saving = false
    @State var folder: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Collection", selection: $folder) {
                    Text("Inbox").tag(nil as String?)
                    ForEach(library.store?.folders ?? [], id: \.self) { Text($0).tag(Optional($0)) }
                }
                TextField("Link or note", text: $text, axis: .vertical).lineLimit(5...10)
                PasteButton(payloadType: String.self) { strings in text = strings.first ?? "" }
                if let error = library.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("New Pin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            defer { saving = false }
                            if await library.save(text: text, folder: folder) { dismiss() }
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
        }
    }
}

private struct MobilePinDetail: View {
    let clip: Clip
    @ObservedObject var store: ClipStore

    private var source: URL? {
        guard let url = URL(string: clip.url), ["http", "https"].contains(url.scheme ?? ""),
              let host = url.host, host != "clipboard.local" else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(clip.displayTitle).font(.largeTitle.bold()).textSelection(.enabled)
                Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                    .font(.subheadline).foregroundStyle(.secondary)
                if let folder = clip.folder {
                    Label(folder, systemImage: "folder").font(.subheadline)
                }
                if let source {
                    Link(destination: source) { Label("Open Original", systemImage: "arrow.up.right") }
                        .buttonStyle(.bordered)
                }
                if !clip.postText.isEmpty, clip.postText != clip.displayTitle {
                    Text(clip.postText).textSelection(.enabled)
                }
                if !clip.notes.isEmpty { Text(clip.notes).textSelection(.enabled) }
                ForEach(clip.media) { media in
                    MobileMediaView(media: media, store: store)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(clip.isFavorite ? "Remove Favorite" : "Add Favorite", systemImage: clip.isFavorite ? "heart.fill" : "heart") {
                Task { await store.toggleFavorite(clip) }
            }
        }
    }
}

private struct MobileMediaView: View {
    let media: ArchivedMedia
    let store: ClipStore
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var preview: URL?
    @State private var tries = 0
    @State private var unavailable = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel(media.altText ?? media.filename ?? "Saved image")
            } else if let player {
                VideoPlayer(player: player)
                    .frame(height: media.kind == .audio ? 88 : 240)
            } else if let file {
                Button(media.filename ?? "Preview Attachment", systemImage: "doc") { preview = file }
            } else if unavailable {
                Button("Retry Attachment", systemImage: "arrow.clockwise") {
                    unavailable = false
                    tries += 1
                }
            } else {
                ProgressView("Loading attachment…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: tries) {
            if media.kind == .image,
               let data = try? await store.loadDecryptedMediaBytes(for: media),
               let decoded = UIImage(data: data) {
                image = decoded
            } else if let url = await store.decryptedMediaTempURL(for: media) {
                if media.kind == .video || media.kind == .audio { player = AVPlayer(url: url) }
                else { file = url }
            } else {
                unavailable = true
            }
        }
        .quickLookPreview($preview)
    }
}
