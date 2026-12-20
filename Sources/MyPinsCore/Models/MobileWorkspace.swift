// SPDX-License-Identifier: AGPL-3.0-or-later
#if os(iOS)
import SwiftUI

/// The same tools as the desktop library, arranged as peers on a sheet.
public struct MobileWorkspace<Settings: View>: View {
    @ObservedObject var store: ClipStore
    @Binding var mode: GalleryViewMode
    @Binding var size: Double
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var tool: Tool?
    @State private var requested: UUID?
    @State private var share = false
    @State private var busy = false
    @State private var naming = false
    @State private var name = ""
    @State private var analyzing = false
    @AppStorage("showSiteIcons") private var icons = true
    @AppStorage("galleryCaptions") private var captions = true
    @AppStorage("galleryDetail") private var detail: CaptionDetail = .none
    @AppStorage("galleryGap") private var gap = 10.0
    @AppStorage("galleryRadius") private var radius = 10.0
    @AppStorage("gallerySurface") private var surface = 0
    @AppStorage("libraryTheme") private var theme = 0
    @AppStorage("keepCollectionView") private var keep = true
    private let settings: Settings
    private let open: (UUID) -> Void
    private let folders: () -> Void

    public init(store: ClipStore, mode: Binding<GalleryViewMode>, size: Binding<Double>,
                open: @escaping (UUID) -> Void, folders: @escaping () -> Void,
                @ViewBuilder settings: () -> Settings) {
        self.store = store
        _mode = mode
        _size = size
        self.open = open
        self.folders = folders
        self.settings = settings()
    }

    private enum Tool: Int, Identifiable {
        case note, cleanup, filters, tags, links, color, info, keys, slides, notes, commands, share, snapshots
        var id: Int { rawValue }
    }

    public var body: some View {
        NavigationStack {
            Form {
                if page == 0 { appearance }
                else if page == 1 { actions }
                else {
                    settings
                    Section("Library and Capture") { CaptureRules(store: store) }
                    Section {
                        Button("Clean Up Library", systemImage: "externaldrive") { tool = .cleanup }
                        Button("Gallery Shortcuts", systemImage: "keyboard") { tool = .keys }
                        Button("Rebuild Search Index", systemImage: "arrow.triangle.2.circlepath") {
                            busy = true
                            Task { await store.refreshStateFromVault(rebuild: true); busy = false }
                        }.disabled(busy || store.isBusy)
                        Button("Index Images on Device", systemImage: "text.viewfinder") { analyzing.toggle() }
                            .overlay(alignment: .trailing) { if analyzing { ProgressView() } }
                            .task(id: analyzing) {
                                guard analyzing else { return }
                                for pin in store.clips where pin.visual == nil {
                                    guard store.isUnlocked, !Task.isCancelled else { return }
                                    await store.analyzeImage(pin)
                                }
                                analyzing = false
                            }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Library", selection: $page) {
                        Text("View").tag(0)
                        Text("Tools").tag(1)
                        Text("Settings").tag(2)
                    }.pickerStyle(.segmented).fixedSize(horizontal: false, vertical: true)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .sheet(item: $tool, onDismiss: {
            if let requested { open(requested); dismiss() }
            else if share { share = false; tool = .share }
        }) { destination in
            switch destination {
            case .note: NoteEditor(store: store)
            case .cleanup: LibraryCleanup(store: store)
            case .filters: SmartFilters(store: store)
            case .tags: TagBrowser(store: store)
            case .links: LinkBatch(store: store)
            case .color: ColorComposer(store: store)
            case .info: SelectionInfo(store: store)
            case .keys: GalleryKeySettings()
            case .slides: SlideDeck(store: store)
            case .notes: NoteReview(store: store)
            case .commands: LibraryCommands(store: store, requested: $requested, queuedShare: $share)
            case .share: ShareOriginals(store: store, pins: store.clips.filter { store.selection.contains($0.id) })
            case .snapshots: SnapshotSettings(queue: store.snapshots, store: store)
            }
        }
        .alert("New Smart Collection", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { Task { await store.saveSearch(name, query: store.searchQuery) } }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.searches[name] != nil)
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var appearance: some View {
        Section {
            Picker("Layout", selection: $mode) {
                ForEach(GalleryViewMode.allCases.filter { $0.available(for: store.clips.count) == $0 }, id: \.self) { item in
                    Image(systemName: item.systemImage).accessibilityLabel(LocalizedStringKey(item.localizedName)).tag(item)
                }
            }.pickerStyle(.segmented)
            if mode != .list {
                Slider(value: $size, in: 100...340, step: 10) {
                    Text("Thumbnail size")
                } minimumValueLabel: { Image(systemName: "square.grid.3x3") }
                maximumValueLabel: { Image(systemName: "square") }
            }
            Picker("Sort", selection: Binding(get: { store.preferences.sortMode }, set: { store.setSortMode($0) })) {
                ForEach(SortMode.browseModes) { value in Text(value.title).tag(value) }
            }
            MediaAppearance()
            Toggle("Website Icons", isOn: $icons)
            Button("Reshuffle", systemImage: "shuffle") { store.shuffleView(); dismiss() }
                .disabled(store.clips.count < 2)
            if store.isShuffled {
                Button("Reset Shuffle", systemImage: "arrow.uturn.backward") { store.resetShuffle(); dismiss() }
            }
            Toggle("Show Captions", isOn: $captions)
            if captions {
                Picker("Caption Detail", selection: $detail) {
                    ForEach(CaptionDetail.allCases, id: \.self) { value in Text(LocalizedStringKey(value.rawValue)).tag(value) }
                }
            }
        }
        Section {
            Picker("Spacing", selection: $gap) {
                ForEach([0.0,4,8,10,14,18,24,32,48,64,80,96], id: \.self) { Text("\(Int($0)) pt").tag($0) }
            }
            Picker("Corners", selection: $radius) {
                ForEach([0.0,6,10,18], id: \.self) { Text("\(Int($0)) pt").tag($0) }
            }
            Picker("Library Appearance", selection: $theme) {
                Text("System").tag(0); Text("Light").tag(1); Text("Dark").tag(2)
            }
            Picker("Background", selection: $surface) {
                Text("System").tag(0); Text("Light").tag(1); Text("Dark").tag(2)
            }
            Toggle("Keep View When Switching Collections", isOn: $keep)
            Button("Website Snapshots", systemImage: "globe") { tool = .snapshots }
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            if let title = store.undoTitle {
                Button(AppLanguage.text("Undo ") + title, systemImage: "arrow.uturn.backward") { Task { await store.replayHistory(redo: false) } }
            }
            if let title = store.redoTitle {
                Button(AppLanguage.text("Redo ") + title, systemImage: "arrow.uturn.forward") { Task { await store.replayHistory(redo: true) } }
            }
            Button("Quick Actions", systemImage: "command") { tool = .commands }
            Button("Build Filter…", systemImage: "line.3.horizontal.decrease") { tool = .filters }
            Button("Manage Tag Folders", systemImage: "tag") { tool = .tags }
            Button("Slideshow", systemImage: "play.rectangle") { tool = .slides }
            Button("Info", systemImage: "info.circle") { tool = .info }
            StackPicker(store: store)
            if store.similarPin != nil {
                Button("Clear Similarity Sort") { store.rankSimilar(to: nil); dismiss() }
            }
        }
        Section {
            Button("Connected Folders", systemImage: "folder") { folders(); dismiss() }
            Button("Import Links", systemImage: "link.badge.plus") { tool = .links }
            Button("New Note", systemImage: "square.and.pencil") { tool = .note }
            Button("Save Color", systemImage: "eyedropper") { tool = .color }
            Button("Review Note Changes", systemImage: "doc.badge.clock") { tool = .notes }
            MeaningLimitPicker()
        }
        Section("Smart Collections") {
            Button("New Smart Collection") { name = ""; naming = true }.disabled(store.searchQuery.isEmpty)
            ForEach(store.searches.keys.sorted(), id: \.self) { key in
                Button(key) {
                    store.openLibraryFilter(.all)
                    store.searchQuery = store.searches[key] ?? ""
                    dismiss()
                }.swipeActions {
                    Button("Remove", role: .destructive) { Task { await store.saveSearch(key, query: nil) } }
                }
            }
        }
    }
}
#endif
