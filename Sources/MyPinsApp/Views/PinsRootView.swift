// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import Observation
import SwiftUI

@MainActor
@Observable
final class PinsNavigation {
    var showSettings = false
    var showCanvas = false
    var selectedClip: Clip?
    var browseAnchor: UUID?
    var renameSelection = [Clip]()
    var pendingTrash = [UUID]()
    var offersCollectionRemoval = false
    private var trashContinuation: (pin: UUID, neighbors: [UUID])?

    func closePin(in store: ClipStore) {
        if let selectedClip { browseAnchor = selectedClip.id }
        selectedClip = nil
        if store.selecting { store.selecting = false }
    }

    func stepPin(in store: ClipStore, offset: Int) -> Bool {
        guard let selectedClip, let current = store.clips.firstIndex(where: { $0.id == selectedClip.id }) else {
            return false
        }
        let next = current + offset
        if store.clips.indices.contains(next) { self.selectedClip = store.clips[next] }
        return true
    }

    func requestTrash(_ pin: Clip, in store: ClipStore, offerCollectionRemoval: Bool = false) {
        offersCollectionRemoval = offerCollectionRemoval
        var neighbors = [UUID]()
        if let index = store.clips.firstIndex(where: { $0.id == pin.id }) {
            for candidate in [index + 1, index - 1] where store.clips.indices.contains(candidate) {
                neighbors.append(store.clips[candidate].id)
            }
        }
        trashContinuation = (pin.id, neighbors)
        pendingTrash = [pin.id]
    }

    func finishTrash(_ moved: [UUID], in store: ClipStore) {
        guard let continuation = trashContinuation, moved.contains(continuation.pin) else { return }
        trashContinuation = nil
        guard selectedClip?.id == continuation.pin else { return }
        for id in continuation.neighbors {
            if let pin = store.clips.first(where: { $0.id == id && $0.trashedAt == nil }) {
                selectedClip = pin
                return
            }
        }
        closePin(in: store)
    }
}

struct PinsRootView: View {
    enum Presentation {
        case popover
        case window
    }

    @ObservedObject var store: ClipStore
    @ObservedObject var draft: PinCaptureDraft
    @EnvironmentObject private var updater: AppUpdater
    @AppStorage("openOnClick") private var singleClick = true
    @AppStorage("galleryKeys") private var shortcuts = "iatmucflsrgo"
    let presentation: Presentation
    var onOpenMainWindow: (() -> Void)? = nil
    @State var navigation = PinsNavigation()
    @AppStorage("galleryMode") private var mode = GalleryViewMode.masonry
    @AppStorage("gallerySize") private var thumbnailSize = 195.0
    @AppStorage("showLibraryOverview") private var overview = false
    @AppStorage("keepCollectionView") private var keepCollectionView = true
    @AppStorage("galleryCaptions") private var captions = true
    @AppStorage("galleryRadius") private var radius = 10.0
    @State private var references = false
    @State private var isDropTargeted = false

    private var isCompact: Bool { presentation == .popover }

    private func acceptCaptureDrop(_ providers: [NSItemProvider], into collection: String? = nil) -> Bool {
        guard store.isUnlocked, !navigation.showSettings, !draft.isSaving else { return false }
        let files = providers.filter {
            !$0.hasItemConformingToTypeIdentifier(CollectionDrag.contentType.identifier)
        }
        guard !files.isEmpty else { return false }
        let library = store.vaultStatus?.vaultURL
        let (updates, channel) = AsyncStream<(Int, PastedPinContent?)>.makeStream()
        for (index, provider) in files.enumerated() {
            _ = provider.loadTransferable(type: PastedPinContent.self) { result in
                channel.yield((index, try? result.get()))
            }
        }
        Task {
            var items = Array<PastedPinContent?>(repeating: nil, count: files.count)
            var remaining = items.count
            for await (index, item) in updates {
                items[index] = item
                remaining -= 1
                if remaining == 0 { break }
            }
            channel.finish()
            let decoded = items.compactMap { $0 }
            guard !decoded.isEmpty, store.vaultStatus?.vaultURL == library, !navigation.showSettings else { return }
            if let collection {
                _ = draft.drop(decoded, into: collection)
            } else if draft.drop(decoded) {
                navigation.selectedClip = nil
            }
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isCompact || navigation.selectedClip == nil || navigation.showSettings || !store.isUnlocked {
                headerBar
                Divider()
            }
            if !navigation.showSettings && store.isUnlocked && store.vaultStatus?.locationKind == .iCloudDrive {
                DeviceApprovals(store: store)
            }

            if navigation.showSettings {
                SettingsView(store: store, draft: draft)
            } else if store.waitingForSavedLibrary {
                ContentUnavailableView {
                    Label("Waiting for Your Library", systemImage: "externaldrive")
                } description: {
                    if let error = store.lastError {
                        Text(verbatim: error)
                    } else {
                        Text("myPins will reconnect when your saved drive or cloud folder becomes available.")
                    }
                } actions: {
                    Button("Retry") { store.retrySavedLibrary() }
                }
            } else if store.vaultStatus == nil && store.lastError == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !store.isUnlocked {
                UnlockVaultView(store: store)
            } else if let selected = navigation.selectedClip {
                let clip = store.clips.first(where: { $0.id == selected.id })
                    ?? store.recentClips.first(where: { $0.id == selected.id })
                    ?? selected
                ClipDetailView(
                    store: store,
                    clip: clip,
                    isCompact: isCompact,
                    onBack: { navigation.closePin(in: store) },
                    onTrash: { navigation.requestTrash(clip, in: store) },
                    onFilterByHandle: { handle in
                        navigation.selectedClip = nil
                        searchForAuthor(handle)
                    }
                )
                .id(clip.id)
            } else {
                mainFeedView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .rotationFailure(store)
        .background {
            if !isCompact, store.isUnlocked, !navigation.showSettings, !navigation.showCanvas,
               !store.selecting, store.clips.count > 1, (shortcuts == "iatmucflsrgo" || !shortcuts.contains("r")) {
                Button("Reshuffle") {
                    if let current = navigation.selectedClip {
                        navigation.selectedClip = store.clips.filter { $0.id != current.id }.randomElement()
                    } else { store.shuffleView() }
                }.keyboardShortcut("r", modifiers: [])
                    .frame(width: 0, height: 0).clipped().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onChange(of: store.selectedFolder) { _, _ in
            navigation.browseAnchor = nil
            if !keepCollectionView { navigation.showCanvas = false; mode = .grid }
        }
        .onChange(of: store.collectionReveal) { _, id in
            if id != nil {
                navigation.showCanvas = false
                navigation.selectedClip = nil
            }
        }
        .onDrop(of: [.folder, .image, .fileURL, .url, .text, .data], isTargeted: Binding(
            get: { isDropTargeted },
            set: { isDropTargeted = $0 && store.isUnlocked && !navigation.showSettings }
        )) { acceptCaptureDrop($0) }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
        .renamePinsSheet(Binding(get: { navigation.renameSelection }, set: { navigation.renameSelection = $0 }), store: store)
        .trashRequest(Binding(get: { navigation.pendingTrash }, set: { navigation.pendingTrash = $0 }),
                      store: store, offerCollectionRemoval: navigation.offersCollectionRemoval) { moved in
            navigation.finishTrash(moved, in: store)
        }
        .onChange(of: store.vaultStatus?.vaultURL) { _, _ in
            navigation.pendingTrash = []
            navigation.renameSelection = []
            navigation.selectedClip = nil
            navigation.browseAnchor = nil
            draft.overrideFolder = false
            draft.folder = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Label(LocalizedStringKey(navigation.showSettings ? "Settings" : (isCompact ? "myPins" : "Library")),
                  systemImage: navigation.showSettings ? "gearshape" : "pin.fill")
                .font(.headline)
                .labelStyle(.titleAndIcon)

            Spacer()

            if navigation.showSettings {
                Button("Done") {
                    navigation.showSettings = false
                }
                .keyboardShortcut(.escape, modifiers: [])
            } else {
                if !isCompact && store.isUnlocked {
                    if navigation.selectedClip == nil && store.canGoBackInLibrary && !store.selecting {
                        Button("Back", systemImage: "chevron.left") { store.goBackInLibrary() }
                            .labelStyle(.iconOnly)
                    }
                    Picker("View", selection: $navigation.showCanvas) {
                        Label("Library", systemImage: "square.grid.2x2").tag(false)
                        Label("Canvas", systemImage: "rectangle.on.rectangle.angled").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: navigation.showCanvas) { _, _ in navigation.selectedClip = nil }
                }
                updateButton
                toolbarButton("Settings", icon: "gearshape") {
                    navigation.showSettings = true
                }
                if let onOpenMainWindow {
                    toolbarButton("Open Library", icon: "macwindow", action: onOpenMainWindow)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(.bar)
    }

    private var updateButton: some View {
        let update = updater.available
        let canInstall = !store.isBusy && !draft.isSaving

        return Button(
            updater.buttonTitle,
            systemImage: updateIcon
        ) {
            Task {
                if update == nil {
                    await updater.check()
                } else {
                    await updater.install(whileIdle: store, draft: draft)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .disabled(updater.isBusy || updater.currentVersion == nil || (update != nil && !canInstall))
        .help(updater.failure ?? update.map { "Install myPins \($0.version) and relaunch" } ?? "Check for Updates")
    }

    private var updateIcon: String {
        if updater.isBusy { return "arrow.triangle.2.circlepath" }
        if updater.failure != nil { return "exclamationmark.circle" }
        if updater.available != nil { return "arrow.down.to.line" }
        return updater.isCurrent ? "checkmark.circle" : "arrow.down.circle"
    }

    private func toolbarButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
    }

    private var mainFeedView: some View {
        VStack(spacing: 0) {
            if !navigation.showCanvas || !draft.url.isEmpty || draft.capturedAttachment != nil || draft.isSaving {
                quickCaptureSection
                Divider()
            }
            searchAndFilterSection
            if !isCompact && !navigation.showCanvas {
                CollectionBar(store: store, importDrop: { acceptCaptureDrop($0, into: $1) }) {
                    navigation.selectedClip = $0
                }
            }
            Divider()
            if navigation.showCanvas {
                PinCanvasView(store: store) { navigation.selectedClip = $0 }
                    .id(store.canvasCollection)
                    .id(store.vaultStatus?.vaultURL)
            } else {
                HStack(spacing: 0) {
                    if !isCompact && store.showsSidebar {
                        LibrarySidebar(store: store) { acceptCaptureDrop($0, into: $1) }
                        Divider()
                    }
                    clipsFeedSection
                }
            }
        }
    }

    private var quickCaptureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Paste text or drop a link or file…", text: $draft.url)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { draft.save() }

                if !draft.url.isEmpty {
                    Button {
                        draft.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear input & preview")
                }

                PasteButton(payloadType: PastedPinContent.self) { items in
                    draft.paste(items)
                }
                .labelStyle(.iconOnly)
                .help("Paste text, a link, or a file")

                FolderButton(folders: store.folders, current: draft.destination, compact: isCompact) { folder in
                    draft.folder = folder
                    draft.overrideFolder = true
                }

                Button {
                    draft.save()
                } label: {
                    if draft.isSaving || store.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 48)
                    } else {
                        Text("Save")
                            .frame(width: 48)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!draft.canSave)

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        draft.showOptions.toggle()
                    }
                } label: {
                    Image(systemName: draft.showOptions ? "chevron.up" : "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .help("Add tags, notes, or a handle")
            }

            if isCompact, let folder = draft.destination {
                Label("Save to \(folder)", systemImage: "folder")
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }

            if store.isPreviewLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading preview…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let preview = store.activePreview {
                LiveSavePreviewCard(
                    store: store,
                    preview: preview,
                    isCompact: isCompact,
                    clipboardImageData: draft.attachFile ? draft.pastedImageData : nil,
                    onDismiss: { draft.clear() }
                )
            } else if let attachment = draft.capturedAttachment, draft.url.isEmpty {
                HStack(spacing: 8) {
                    if attachment.kind == .image, let img = NSImage(data: attachment.data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 44)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .allowsHitTesting(false)
                    } else {
                        Image(systemName: "doc")
                            .foregroundStyle(.secondary)
                            .frame(width: 56, height: 44)
                    }
                    Text(attachment.filename ?? AppLanguage.text("Pasted Image"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Button("Remove") { draft.removeAttachment() }
                        .controlSize(.small)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if draft.capturedAttachment != nil && !draft.url.isEmpty {
                HStack {
                    Toggle("Attach file", isOn: $draft.attachFile)
                        .toggleStyle(.checkbox)
                    Spacer()
                    Button("Remove File") { draft.removeAttachment() }
                        .controlSize(.small)
                }
                .font(.caption)
            }

            if let feedback = draft.pasteFeedback {
                Label(feedback, systemImage: feedback == "Pin saved" ? "checkmark.circle.fill" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if draft.showOptions {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("@username (optional override)", text: $draft.handle)
                            .textFieldStyle(.roundedBorder)
                    TextField("Tags, comma-separated", text: $draft.tags)
                            .textFieldStyle(.roundedBorder)
                    }
                    TextField("Notes (optional)", text: $draft.notes)
                        .textFieldStyle(.roundedBorder)
                }
                .font(.caption)
            }

            if let statusMessage = store.statusMessage {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if draft.isSaving {
                Text("Saving pin…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = store.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .disabled(draft.isSaving)
    }

    private var searchAndFilterSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    "Search pins",
                    text: Binding(get: { store.searchQuery }, set: { updateSearchQuery($0) })
                )
                .textFieldStyle(.plain)
                .onSubmit {
                    let query = store.searchQuery
                    Task { await store.recordSearch(query) }
                }
                RecentSearchMenu(store: store, select: updateSearchQuery)
                    .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize()
                if !store.searchQuery.isEmpty {
                    Button {
                        store.clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear search")
                }
                if isCompact {
                    Menu {
                        Picker("Filter", selection: $store.selectedFilter) {
                            ForEach(ClipFilter.allCases) { filter in Text(filter.localizedTitle).tag(filter) }
                        }
                        quickMediaFilters
                        Picker("Folder", selection: $store.selectedFolder) {
                            Text("All Folders").tag(nil as String?)
                            ForEach(store.folders, id: \.self) { Text($0).tag($0 as String?) }
                        }
                        Picker("Sort", selection: Binding(get: { store.preferences.sortMode }, set: { store.setSortMode($0) })) {
                            ForEach(SortMode.browseModes) { mode in Text(mode.title).tag(mode) }
                        }
                        if store.selectedFolder != nil || store.selectedFilter != .all {
                            Button("Clear Filters") {
                                store.selectedFolder = nil
                                store.selectedFilter = .all
                            }
                        }
                    } label: {
                        Image(systemName: store.selectedFolder != nil || store.selectedFilter != .all
                                  || LibraryFilterPreset.common.contains { $0.isApplied(to: store.searchQuery) }
                              ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Filter and sort pins")
                    .onChange(of: store.selectedFolder) { _, _ in reloadSearchResults() }
                    .onChange(of: store.selectedFilter) { _, _ in reloadSearchResults() }
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))

            if !isCompact {
                HStack(spacing: 12) {
                    Menu {
                        Picker("Filter pins", selection: $store.selectedFilter) {
                            ForEach(ClipFilter.allCases) { filter in
                                Text(filter.localizedTitle).tag(filter)
                            }
                        }
                        quickMediaFilters
                    } label: {
                        Label(store.selectedFilter.localizedTitle,
                              systemImage: LibraryFilterPreset.common.contains { $0.isApplied(to: store.searchQuery) }
                                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .fixedSize()
                    .onChange(of: store.selectedFilter) { _, _ in reloadSearchResults() }

                    if store.sortMode == .relevance {
                        Label(SortMode.relevance.rawValue, systemImage: SortMode.relevance.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    } else {
                        browseSortMenu
                    }
                }
                if navigation.showCanvas && !store.folders.isEmpty { folderFilterMenu }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var quickMediaFilters: some View {
        Section {
            ForEach(LibraryFilterPreset.common) { preset in
                Button {
                    updateSearchQuery(preset.toggled(in: store.searchQuery))
                } label: {
                    if preset.isApplied(to: store.searchQuery) { Label(preset.title, systemImage: "checkmark") }
                    else { Text(preset.title) }
                }
            }
        }
    }

    private var browseSortMenu: some View {
        Menu {
            Picker("Browse order", selection: Binding(
                get: { store.preferences.sortMode },
                set: { store.setSortMode($0) }
            )) {
                ForEach(SortMode.browseModes) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
            Divider()
            Text(store.preferences.sortMode.explanation)
        } label: {
            Label(store.preferences.sortMode.title, systemImage: store.preferences.sortMode.systemImage)
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(store.preferences.sortMode.explanation)
    }

    private var folderFilterMenu: some View {
        Menu {
            Picker("Folder", selection: $store.selectedFolder) {
                Text("All Folders").tag(nil as String?)
                ForEach(store.folders, id: \.self) { folder in
                    Text(folder).tag(folder as String?)
                }
            }
        } label: {
            Label(store.selectedFolder ?? AppLanguage.text("All Folders"), systemImage: "folder")
                .font(.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .help("Filter by folder")
        .onChange(of: store.selectedFolder) { _, _ in reloadSearchResults() }
    }

    private var clipsFeedSection: some View {
        Group {
            if store.clips.isEmpty && (isCompact || mode == .list || !store.hasGalleryGroups) {
                let hasFilter = !store.searchQuery.isEmpty || store.selectedFilter != .all || store.selectedFolder != nil
                ContentUnavailableView {
                    Label(LocalizedStringKey(hasFilter ? "No matching pins" : "No pins yet"),
                          systemImage: hasFilter ? "magnifyingglass" : "pin")
                } description: {
                    Text(LocalizedStringKey(hasFilter ? "Try a different search or filter." : "Paste text or drop a link or file to get started."))
                } actions: {
                    if !hasFilter, store.vaultStatus?.locationKind == .localFallback {
                        Button("Open iCloud Vault…") { navigation.showSettings = true }
                            .buttonStyle(.link)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isCompact {
                ScrollView {
                    LazyVStack(spacing: 5) { clipCards }.padding(10)
                }
            } else {
                VStack(spacing: 0) {
                    HStack {
                        GalleryControls(store: store, mode: $mode, size: $thumbnailSize, count: store.clips.count)
                        Button("Connected Folders", systemImage: "folder.badge.gearshape") { references = true }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Connected Folders and Eagle Libraries")
                            .sheet(isPresented: $references) {
                                ReferenceBrowser(store: store) { choosing, selected in
                                    Color.clear.fileImporter(isPresented: choosing, allowedContentTypes: [.folder]) { result in
                                        if let url = try? result.get() { selected([url]) }
                                    }
                                }
                            }
                        Button("Overview", systemImage: "rectangle.topthird.inset.filled") { overview.toggle() }
                            .buttonStyle(.borderless).padding(.trailing, 12)
                    }
                    if overview && store.searchQuery.isEmpty && store.selectedFilter == .all && store.selectedFolder == nil {
                        LibraryOverview(store: store) { navigation.selectedClip = $0 }.padding(.horizontal, 12)
                    }
                    PinGallery(store: store, mode: mode, size: thumbnailSize, navigationAnchor: navigation.browseAnchor,
                               importDrop: { acceptCaptureDrop($0, into: $1) }) { clip, thumbnail in
                        if mode == .list {
                            ClipRowView(store: store, clip: clip, isCompact: true,
                                        onSelect: { navigation.selectedClip = clip },
                                        onFilterByHandle: searchForAuthor)
                        } else {
                            VStack(spacing: 0) {
                                thumbnail
                                    .modifier(HoverMovie(store: store, video: clip.media.first {
                                        $0.kind == .video || $0.mimeType.lowercased() == "image/gif"
                                    }, pinID: clip.id))
                                if captions { HStack(spacing: 6) {
                                    PinCaption(clip)
                                    Spacer(minLength: 0)
                                    if clip.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                                    FolderButton(folders: store.folders, current: clip.folder, compact: true) { folder in
                                        Task { await store.moveClip(clip, toFolder: folder) }
                                    }
                                }
                                .padding(.horizontal, 8).frame(height: 36) }
                            }
                            .background(.quaternary.opacity(0.4))
                            .clipShape(.rect(cornerRadius: radius))
                            .contentShape(Rectangle())
                            .onTapGesture(count: singleClick ? 1 : 2) { navigation.selectedClip = clip }
                            .pinFolderMenu(clip: clip, store: store)
                        }
                    }
                }
            }
        }
    }

    private var clipCards: some View {
        ForEach(store.clips) { clip in
            ClipRowView(
                store: store,
                clip: clip,
                isCompact: isCompact,
                onSelect: { navigation.selectedClip = clip },
                onFilterByHandle: searchForAuthor
            )
        }
    }

    private func searchForAuthor(_ handle: String) {
        guard let name = Clip.normalizeHandle(handle),
              let term = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return }
        updateSearchQuery("author:" + term)
    }

    private func updateSearchQuery(_ query: String) {
        guard store.searchQuery != query else { return }
        store.searchQuery = query
        reloadSearchResults()
    }

    private func reloadSearchResults() {
        Task { try? await store.reloadSearchResults() }
    }
}

private struct LiveSavePreviewCard: View {
    @ObservedObject var store: ClipStore
    let preview: LivePostPreview
    let isCompact: Bool
    let clipboardImageData: Data?
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !preview.media.isEmpty {
                if preview.media.count == 1, let first = preview.media.first {
                    RawMediaPreviewView(
                        store: store,
                        data: first.data,
                        mimeType: first.mimeType,
                        kind: first.kind,
                        cacheKey: "preview-\(first.id.uuidString)",
                        displayMode: .fill,
                        showVideoControls: false
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: isCompact ? 84 : 150)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(preview.media.prefix(6)) { item in
                                RawMediaPreviewView(
                                    store: store,
                                    data: item.data,
                                    mimeType: item.mimeType,
                                    kind: item.kind,
                                    cacheKey: "preview-\(item.id.uuidString)",
                                    displayMode: .fill,
                                    showVideoControls: false
                                )
                                .frame(width: isCompact ? 104 : 170, height: isCompact ? 76 : 130)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .allowsHitTesting(false)
                            }
                        }
                    }
                }
            } else if let clipboardImageData, let img = NSImage(data: clipboardImageData) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                .frame(height: isCompact ? 84 : 130)
                .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                .allowsHitTesting(false)
            }

            HStack(spacing: 6) {
                if let handle = preview.draft.uploaderHandle {
                    Text(handle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Text(preview.draft.platform)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !preview.media.isEmpty {
                    Label("\(preview.media.count) ready", systemImage: "photo.on.rectangle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear preview", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Clear preview")
            }

            let summary = preview.draft.title.isEmpty ? preview.draft.postText : preview.draft.title
            if !summary.isEmpty {
                Text(summary)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }
}
