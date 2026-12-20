// SPDX-License-Identifier: AGPL-3.0-or-later

import AVKit
import ImageIO
import MyPinsCore
import QuickLook
import SwiftUI

struct MobilePinsView: View {
    @ObservedObject var library: MobileLibrary
    @ObservedObject var store: ClipStore
    let showSync: () -> Void
    let chooseFolder: () -> Void
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var viewOptions = false
    @AppStorage("automaticClipboardPreview", store: .standard) private var automaticPreview = true
    @AppStorage("mobileGalleryMode") private var mode = GalleryViewMode.masonry
    @AppStorage("mobileThumbnailSize") private var thumbnailSize = 145.0
    @AppStorage("mobileCanvas") private var canvas = false
    @AppStorage("keepCollectionView") private var keepCollectionView = true
    @AppStorage("galleryCaptions") private var captions = true
    @AppStorage("galleryRadius") private var radius = 10.0
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var linked: Clip?
    @State private var references = false
    @State private var showsComposer = false

    var body: some View {
        if store.isUnlocked {
            pins
        } else if store.vaultStatus != nil || store.lastError != nil {
            MobileUnlockView(library: library, store: store, chooseFolder: chooseFolder)
                .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Sync", systemImage: "icloud", action: showSync) } }
        } else {
            ProgressView("Opening library…")
        }
    }

    private var pins: some View {
        VStack(spacing: 0) {
            if !store.selecting {
                HStack(spacing: 8) {
                    CollectionBar(store: store, sync: showSync, options: { viewOptions = true }) { linked = $0 }
                    #if LIVECONTAINER
                    MobileUpdateButton(onlyWhenAvailable: true)
                    #endif
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
            }
            if canvas {
                MobileCanvas(store: store).id(store.canvasCollection)
            } else {
                HStack(spacing: 0) {
                    if sizeClass == .regular && store.showsSidebar {
                        LibrarySidebar(store: store)
                        Divider()
                    }
                    VStack(spacing: 0) {
                        if mode == .list && !store.selecting {
                            list
                        } else {
                            PinGallery(store: store, mode: mode, size: thumbnailSize) { clip, thumbnail in
                                NavigationLink(value: clip.id) {
                                    VStack(spacing: 0) {
                                        thumbnail
                                        if captions { HStack {
                                            PinCaption(clip)
                                            Spacer(minLength: 0)
                                            if clip.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                                        }
                                        .padding(.horizontal, 8).frame(height: 36) }
                                    }
                                    .background(.quaternary.opacity(0.4))
                                    .clipShape(.rect(cornerRadius: radius))
                                }
                                .buttonStyle(.plain)
                                .modifier(TouchMoviePreview(store: store, clip: clip, captions: captions))
                                .mobileCollectionActions(clip, store: store)
                            }
                        }
                    }
                    .overlay {
                        if !canvas && store.clips.isEmpty {
                            if store.searchQuery.isEmpty, store.selectedFolder == nil, store.selectedFilter == .all {
                                ContentUnavailableView {
                                    Label("No Pins Yet", systemImage: "pin")
                                } description: {
                                    Text(LocalizedStringKey(library.isLocal ? "Your pins are saved on this device." : "Your pins sync with iCloud."))
                                } actions: {
                                    Button("Add a Pin", systemImage: "plus") { showsComposer = true }
                                        .buttonStyle(.borderedProminent)
                                }
                            } else {
                                ContentUnavailableView("No Matching Pins", systemImage: "magnifyingglass")
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.selecting {
                CollectionBar(store: store) { linked = $0 }
                    .padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial)
            } else {
                ZStack {
                    QuickPinShelf(library: library, folder: store.selectedFolder, canvas: $canvas,
                                  search: { searching = true }, compose: { showsComposer = true })
                        .opacity(showSearch ? 0 : 1)
                        .allowsHitTesting(!showSearch).accessibilityHidden(showSearch)
                        .frame(height: showSearch ? 0 : nil)
                    if showSearch {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Search pins", text: $store.searchQuery)
                                .focused($searchFocused).submitLabel(.search)
                                .autocorrectionDisabled()
                                .onAppear { searchFocused = true }
                            Button("Close", systemImage: "xmark.circle.fill") {
                                store.searchQuery = ""
                                searching = false
                                searchFocused = false
                            }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                        }
                        .padding(.leading, 16).padding(.trailing, 4).frame(height: 54)
                        .background(.regularMaterial, in: Capsule())
                        .frame(maxWidth: 500).padding(.horizontal, 14).padding(.vertical, 6)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .rotationFailure(store)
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
        .task(id: library.linkedID) {
            guard let id = library.linkedID else { return }
            let pin = await store.linkedPin(id)
            guard library.linkedID == id, !Task.isCancelled else { return }
            linked = pin
            library.linkedID = nil
        }
        .navigationDestination(item: $linked) { pin in MobilePinDetail(clip: pin, store: store) }
        .navigationDestination(for: UUID.self) { id in
            if let clip = store.clips.first(where: { $0.id == id }) {
                MobilePinDetail(clip: clip, store: store)
            } else {
                ContentUnavailableView("Pin Unavailable", systemImage: "pin.slash")
            }
        }
        .sheet(isPresented: $viewOptions) {
            NavigationStack {
                Form {
                    Section {
                        GalleryControls(store: store, mode: $mode, size: $thumbnailSize, count: store.clips.count)
                            .listRowInsets(EdgeInsets())
                        Picker("Filter", selection: $store.selectedFilter) {
                            ForEach(ClipFilter.allCases) { filter in Text(filter.localizedTitle).tag(filter) }
                        }
                    }
                    Section {
                        Button("Connected Folders", systemImage: "folder.badge.gearshape") {
                            viewOptions = false
                            references = true
                        }
                        NavigationLink("Settings") {
                            Form {
                                Toggle("Automatic Clipboard Preview", isOn: $automaticPreview)
                                Button("Paste Permissions", systemImage: "gear") {
                                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                                }
                                LanguagePicker()
                                Section("Library and Capture") { CaptureRules(store: store) }
                            }.navigationTitle("Settings")
                        }
                    }
                }
                .navigationTitle("View").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { viewOptions = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: store.selecting) { _, selecting in if selecting { canvas = false } }
        .onChange(of: store.selectedFolder) { _, _ in
            if !keepCollectionView { canvas = false; mode = .grid }
            reload()
        }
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

    private var showSearch: Bool { searching || !store.searchQuery.isEmpty }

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
    var body: some View {
        Form {
            if !library.isLocal {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting to your Mac…")
                    }
                    Text("Keep myPins open on both devices. Your paired Mac can connect automatically.")
                    if let fingerprint = library.cloudIdentifier {
                        DisclosureGroup("Approve from another Mac") {
                            Text("In the Mac menu bar, click myPins and approve the device matching this identifier.")
                            Text(fingerprint).monospaced().textSelection(.enabled)
                        }
                    }
                    if let status = library.pairingStatus { Text(status).font(.footnote).foregroundStyle(.secondary) }
                }
                Button("Check Connection") { Task { await library.refresh() } }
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

    @State private var expanded: ArchivedMedia?
    @State private var tools = false
    private var source: URL? {
        guard let url = URL(string: clip.url), ["http", "https"].contains(url.scheme ?? ""),
              let host = url.host, host != "clipboard.local" else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(clip.media) { media in
                    MobileMediaView(media: media, pinID: clip.id, store: store, tools: tools, expanded: $expanded)
                }
                Text(clip.displayTitle).font(.title3.bold()).textSelection(.enabled)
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
                    LinkedText(store.clips.first { $0.id == clip.id }?.postText ?? clip.postText)
                }
                if !clip.notes.isEmpty { LinkedText(clip.notes) }
                if tools { PinInfo(clip, store: store) }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .expandedPictures($expanded, pin: clip, store: store)
        .toolbar(.visible, for: .navigationBar)
        .rotationFailure(store)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("More…", systemImage: "ellipsis.circle") {
                RotationActions(store: store, pins: [clip])
                Toggle("Details & Tools", isOn: $tools)
            }
            Button(LocalizedStringKey(clip.isFavorite ? "Remove Favorite" : "Add Favorite"), systemImage: clip.isFavorite ? "heart.fill" : "heart") {
                Task { await store.toggleFavorite(clip) }
            }
        }
    }
}

/// Keep a single decoded frame in the view instead of retaining a full animation.
private actor GIFFrames {
    private let source: CGImageSource
    private let count: Int
    private var index = 0

    init?(_ bytes: Data) {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetCount(source) > 1 else { return nil }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func next() -> (CGImage, Double)? {
        let options = [kCGImageSourceShouldCache: false,
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { return nil }
        let metadata = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString:Any]
        let gif = metadata?[kCGImagePropertyGIFDictionary] as? [CFString:Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        index = (index + 1) % count
        return (image, delay.isFinite && delay >= 0.02 ? min(delay, 3600) : 0.1)
    }
}

private struct MobileMediaView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: GIFFrames?
    @State private var paused = false
    let media: ArchivedMedia
    let pinID: UUID
    let store: ClipStore
    let tools: Bool
    @Binding var expanded: ArchivedMedia?
    @State private var image: UIImage?
    @State private var file: URL?
    @State private var preview: URL?
    @State private var tries = 0
    @State private var unavailable = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .onTapGesture { expanded = media }.accessibilityAddTraits(.isButton)
                    .accessibilityLabel(media.altText ?? media.filename ?? AppLanguage.text("Saved image"))
                HStack {
                    ImageTools(store: store, pinID: pinID, media: media)
                    if frames != nil && !reduceMotion {
                        Button(LocalizedStringKey(paused ? "Play GIF" : "Pause GIF"), systemImage: paused ? "play.fill" : "pause.fill") {
                            paused.toggle()
                        }.labelStyle(.iconOnly)
                    }
                }
            } else if let file {
                if media.kind == .audio || media.kind == .video {
                    PinPlayer(store: store, pinID: pinID, media: media, url: file, showsTools: tools)
                } else if media.isPDF {
                    DocumentReader(url: file)
                } else {
                    Button(media.filename ?? AppLanguage.text("Preview Attachment"), systemImage: "doc") { preview = file }
                }
                ShareLink(item: file)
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
                guard !Task.isCancelled, store.isUnlocked else { return }
                image = decoded
                if media.mimeType.lowercased() == "image/gif" { frames = GIFFrames(data) }
            } else if let url = await store.decryptedMediaTempURL(for: media) {
                file = url
            } else {
                unavailable = true
            }
        }
        .task(id: frames != nil && !paused && !reduceMotion && phase == .active) {
            guard let frames, !paused, !reduceMotion, phase == .active else { return }
            while !Task.isCancelled, store.isUnlocked, let (frame, delay) = await frames.next() {
                guard !Task.isCancelled, store.isUnlocked else { return }
                image = UIImage(cgImage: frame)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
        .quickLookPreview($preview)
    }
}
