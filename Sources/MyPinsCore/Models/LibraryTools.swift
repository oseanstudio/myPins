// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct MeaningLimitPicker: View {
    @AppStorage("meaningMatchLimit") private var limit = 50
    var body: some View {
        Picker("Matches per Search", selection: $limit) {
            ForEach(MeaningLimit.options, id: \.self) { n in Text(verbatim: String(n)).tag(n) }
        }.pickerStyle(.menu)
    }
}

struct LibraryTools: View {
    @ObservedObject var store: ClipStore
    let openPin: (Clip) -> Void
    var options: (() -> Void)? = nil
    var sync: (() -> Void)? = nil
    var inspect: (() -> Void)? = nil
    var createFolder: (() -> Void)? = nil
    @State private var requested: UUID?
    @State private var feedback = false

    @State private var keys = false
    @State private var tagBrowser = false
    @State private var cleanup = false
    @State private var rebuilding = false
    @State private var filtering = false
    @State private var reviewNotes = false
    @State private var newNote = false
    @State private var showColors = false
    @State private var importLinks = false
    @State private var slideshow = false
    @State private var finding = false
    @State private var phrase = ""
    @State private var commands = false
    @State private var queuedShare = false
    @State private var sharingSelection = false
    @State private var naming = false
    @State private var name = ""
    @State private var scanning = false
    @State private var progress = 0
    @State private var task: Task<Void, Never>?

    func search(_ query: String) {
        store.searchQuery = query
        Task { try? await store.reloadSearchResults() }
    }

    var body: some View {
        Menu {
            if let options { Button("View", systemImage: "slider.horizontal.3", action: options) }
            Button("Select Pins", systemImage: "checkmark.circle") { store.selecting = true }
            Button("Quick Actions", systemImage: "command") { commands = true }
            if let sync { Button("Sync", systemImage: "icloud", action: sync) }
            Menu("More…", systemImage: "ellipsis.circle") {
                if let inspect { Button("Info", systemImage: "info.circle", action: inspect) }
                if options != nil { StackPicker(store: store) }
                Menu("Library", systemImage: "books.vertical") {
                    if let createFolder { Button("New Collection", systemImage: "folder.badge.plus", action: createFolder) }
                    Button("New Note", systemImage: "square.and.pencil") { newNote = true }
                        .keyboardShortcut("n", modifiers: .command)
                    Button("Save Color", systemImage: "eyedropper") { showColors = true }
                    Button("Review Note Changes", systemImage: "doc.badge.clock") { reviewNotes = true }
                    Button("Import Links", systemImage: "link.badge.plus") { importLinks = true }
                    Button("Slideshow", systemImage: "play.rectangle") { slideshow = true }
                    Button("Trash", systemImage: "trash") {
                        store.selectedFolder = nil
                        store.selectedFilter = .trash
                        search("")
                    }
                }
                Menu("Search", systemImage: "magnifyingglass") {
                    Button("Search by Meaning", systemImage: "sparkle.magnifyingglass") { finding = true }
                    MeaningLimitPicker()
                    Menu("Sort", systemImage: "arrow.up.arrow.down") {
                        ForEach(SortMode.browseModes) { mode in
                            Button(mode.title, systemImage: store.preferences.sortMode == mode ? "checkmark" : mode.systemImage) {
                                store.setSortMode(mode)
                            }
                        }
                    }
                    Menu("Filter", systemImage: "line.3.horizontal.decrease.circle") {
                        Button("Build Filter…", systemImage: "slider.horizontal.3") { filtering = true }
                        Button("Clear Search") { store.clearSearch() }
                        ForEach(["image","video","audio","document","pdf","gif","link","note"], id: \.self) { type in
                            Button(type.capitalized) { search("type:" + type) }
                        }
                        Divider()
                        Button("Untagged") { search("is:untagged") }
                        Button("Duplicate Files") { search("is:duplicate") }
                        Button("With Notes") { search("has:notes") }
                        ForEach(["portrait","landscape","square"], id: \.self) { shape in
                            Button(shape.capitalized) { search("shape:" + shape) }
                        }
                    }
                    Menu("Smart Collections", systemImage: "folder.badge.gearshape") {
                        Button("Save Current Search") { name = ""; naming = true }
                            .disabled(store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        ForEach(store.searches.keys.sorted(), id: \.self) { key in
                            Button(key) {
                                store.selectedFolder = nil
                                store.selectedFilter = .all
                                search(store.searches[key] ?? "")
                            }
                        }
                        if !store.searches.isEmpty {
                            Menu("Remove") {
                                ForEach(store.searches.keys.sorted(), id: \.self) { key in
                                    Button(key, role: .destructive) { Task { await store.saveSearch(key, query: nil) } }
                                }
                            }
                        }
                    }
                    Menu("Tags", systemImage: "tag") {
                        Button("Manage Tag Folders") { tagBrowser = true }
                        Divider()
                        let paths = CollectionTree.ordered(Array(Set(store.clips.flatMap(\.tags))).sorted())
                        ForEach(paths, id: \.self) { tag in
                            let parts = tag.split(separator: "/")
                            let title = String(repeating: "    ", count: max(0, parts.count - 1)) + String(parts.last ?? "")
                            Button(title) { search("tag:" + (tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? tag)) }
                        }
                    }
                    if store.similarPin != nil {
                        Button("Clear Similarity Sort", systemImage: "xmark.circle") { store.rankSimilar(to: nil) }
                    }
                }
                Menu("Settings", systemImage: "gearshape") {
                    Button("Gallery Shortcuts", systemImage: "keyboard") { keys = true }
                    Button("Clean Up Library", systemImage: "externaldrive") { cleanup = true }
                    Button(LocalizedStringKey(rebuilding ? "Rebuilding…" : "Rebuild Search Index"), systemImage: "arrow.triangle.2.circlepath") {
                        rebuilding = true
                        Task {
                            await store.refreshStateFromVault(rebuild: true)
                            rebuilding = false
                        }
                    }.disabled(rebuilding || store.isBusy)
                    if scanning {
                        Button("Stop Analysis (\(progress) processed)") { task?.cancel() }
                    } else {
                        Button("Index Images on Device", systemImage: "text.viewfinder") {
                            scanning = true
                            progress = 0
                            let clips = store.clips.filter { $0.visual?.imageSignature == nil }
                            task = Task {
                                defer { scanning = false }
                                for clip in clips {
                                    guard !Task.isCancelled, store.isUnlocked else { break }
                                    await store.analyzeImage(clip)
                                    progress += 1
                                }
                            }
                        }
                    }
                }
                Button("Send Feedback", systemImage: "bubble.left") { feedback = true }
            }
            if store.undoTitle != nil || store.redoTitle != nil { Divider() }
            if let title = store.undoTitle {
                Button(AppLanguage.text("Undo ") + title, systemImage: "arrow.uturn.backward") { Task { await store.replayHistory(redo: false) } }
            }
            if let title = store.redoTitle {
                Button(AppLanguage.text("Redo ") + title, systemImage: "arrow.uturn.forward") { Task { await store.replayHistory(redo: true) } }
            }
        } label: {
            if scanning { Text("\(progress)") } else { Image(systemName: "ellipsis.circle").font(options == nil ? .body : .title3)
                    .frame(width: options == nil ? nil : 44, height: options == nil ? nil : 44).contentShape(Rectangle()) }
        }.buttonStyle(.borderless).fixedSize().accessibilityLabel("Library Tools")
        .background {
            Button("Quick Actions") { commands = true }
                .keyboardShortcut("k", modifiers: .command)
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .background {
            Button("Send Feedback") { feedback = true }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .sheet(isPresented: $feedback) { FeedbackView(store: store) }
        .sheet(isPresented: $keys) { GalleryKeySettings() }
        .sheet(isPresented: $tagBrowser) { TagBrowser(store: store) }
        .sheet(isPresented: $cleanup) { LibraryCleanup(store: store) }
        .sheet(isPresented: $filtering) { SmartFilters(store: store) }
        .sheet(isPresented: $reviewNotes) { NoteReview(store: store) }
        .sheet(isPresented: $newNote) { NoteEditor(store: store) }
        .sheet(isPresented: $showColors) { ColorComposer(store: store) }
        .sheet(isPresented: $importLinks) { LinkBatch(store: store) }
        #if os(macOS)
        .sheet(isPresented: $slideshow) { SlideDeck(store: store) }
        #else
        .fullScreenCover(isPresented: $slideshow) { SlideDeck(store: store) }
        #endif
        .sheet(isPresented: $commands, onDismiss: {
            if queuedShare {
                queuedShare = false
                sharingSelection = store.isUnlocked
                return
            }
            guard let id = requested else { return }
            requested = nil
            Task { if let pin = await store.linkedPin(id) { openPin(pin) } }
        }) { LibraryCommands(store: store, requested: $requested, queuedShare: $queuedShare) }
        .sheet(isPresented: $sharingSelection) {
            ShareOriginals(store: store, pins: store.clips.filter { store.selection.contains($0.id) })
        }
        .alert("Search by Meaning", isPresented: $finding) {
            TextField("Describe what you want to find", text: $phrase)
            Button("Cancel", role: .cancel) {}
            Button("Search") { search("similar:" + phrase) }.disabled(phrase.trimmingCharacters(in: .whitespaces).isEmpty)
        } message: { Text("Ranks pins using English text and image labels on this device. Uses exact text if the language model is unavailable.") }
        .alert("New Smart Collection", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await store.saveSearch(name, query: store.searchQuery) } }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || store.searches[name] != nil)
        } message: { Text("Match this search across all active pins.") }
        .onDisappear { task?.cancel() }
    }
}

public extension View {
    func trashRequest(_ pending: Binding<[UUID]>, store: ClipStore, offerCollectionRemoval: Bool = false,
                      finished: @escaping @MainActor ([UUID]) -> Void = { _ in }) -> some View {
        modifier(TrashRequest(pending: pending, store: store, offerCollectionRemoval: offerCollectionRemoval, finished: finished))
    }
}

private struct TrashRequest: ViewModifier {
    @Binding var pending: [UUID]
    let store: ClipStore
    let offerCollectionRemoval: Bool
    let finished: @MainActor ([UUID]) -> Void
    @State private var confirmation = false
    @State private var collections = Set<String>()
    @State private var targets = [UUID]()
    @State private var targetVault: URL?

    @MainActor private func move(_ ids: [UUID], from vault: URL?, removing memberships: Set<String> = []) {
        guard !ids.isEmpty, let vault else { return }
        Task {
            guard store.isUnlocked, store.vaultStatus?.vaultURL == vault,
                  memberships.isEmpty || store.removableCollectionMemberships(for: ids) == memberships else { return }
            if await store.batch(ids, edit: { _, pin in
                guard pin.trashedAt == nil else { return }
                if memberships.isEmpty { pin.trashedAt = Date() }
                else { pin.removeMemberships(memberships) }
            }), store.isUnlocked, store.vaultStatus?.vaultURL == vault { finished(ids) }
        }
    }
    func body(content: Content) -> some View {
        content.onChange(of: pending) { _, ids in
            guard !ids.isEmpty else { return }
            pending = []
            collections = offerCollectionRemoval ? store.removableCollectionMemberships(for: ids) : []
            if !collections.isEmpty || store.appearance.bool(forKey: "askBeforeTrash") {
                targets = ids
                targetVault = store.vaultStatus?.vaultURL
                confirmation = true
            } else { move(ids, from: store.vaultStatus?.vaultURL) }
        }
        .confirmationDialog(collections.isEmpty ? "Move to Trash" : "Remove from Current Collections",
                            isPresented: $confirmation, titleVisibility: .visible) {
            if !collections.isEmpty {
                Button("Remove from Current Collections") { move(targets, from: targetVault, removing: collections) }
            }
            Button("Move to Trash", role: .destructive) { move(targets, from: targetVault) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct BatchBar: View {
    @State private var trash = [UUID]()
    @ObservedObject var store: ClipStore
    @State private var editing = false
    @State private var sharingFiles = false
    @State private var renameSelection = [Clip]()
    @State private var transferring = false
    @State private var namingStack = false
    @State private var stackName = ""
    @State private var deleting = false

    private var selected: [Clip] { store.clips.filter { store.selection.contains($0.id) } }
    var body: some View {
        let pins = selected
        let ids = pins.map(\.id)
        HStack {
            Button("Done") { store.selecting = false }.keyboardShortcut(.cancelAction)
            Spacer()
            Button(LocalizedStringKey(ids.count == store.clips.count ? "Clear" : "Select All")) {
                store.selection = ids.count == store.clips.count ? [] : Set(store.clips.map(\.id))
            }
            Menu("\(ids.count) Selected") {
                if store.selectedFilter == .trash {
                    Button("Restore") { Task { _ = await store.batch(ids) { _, pin in pin.trashedAt = nil } } }
                    Button("Delete Permanently", role: .destructive) { deleting = true }
                } else {
                    RotationActions(store: store, pins: pins)
                    Button("Edit Pins", systemImage: "pencil") { editing = true }
                    Button("Rename", systemImage: "text.cursor") { renameSelection = pins }
                    Button("Transfer to Library…", systemImage: "folder.badge.arrow.forward") { transferring = true }
                    Menu("Stack", systemImage: "square.stack.3d.up") {
                        Button("New Stack…") { stackName = ""; namingStack = true }
                        ForEach(store.stackChildren) { child in
                            Button(AppLanguage.text("Add to ") + child.id) { group(ids, name: child.id) }
                        }
                        if pins.contains(where: { ($0.stackPath?.count ?? 0) > store.stackPath.count }) {
                            Button("Remove One Level") { group(ids, name: nil) }
                        }
                        if !store.stackPath.isEmpty {
                            Button("Remove from Current Stack") { group(ids, name: nil, current: true) }
                        }
                    }
                    Menu("Move to Collection") {
                        Button("Inbox") { move(ids, nil) }
                        ForEach(store.folders, id: \.self) { name in Button(name) { move(ids, name) } }
                    }
                    if !store.folderSelection.isEmpty {
                        Button("Remove from Current Collections") {
                            let paths = store.folderSelection
                            Task { _ = await store.batch(ids) { _, pin in pin.removeMemberships(paths) } }
                        }
                    }
                    Menu("Also Add to Collection") {
                        ForEach(store.folders, id: \.self) { name in
                            Button(name) {
                                Task {
                                    _ = await store.batch(ids) { _, pin in
                                        if pin.folder == nil { pin.folder = name }
                                        else if !pin.paths.contains(name) { pin.additionalFolders = (pin.additionalFolders ?? []) + [name] }
                                    }
                                }
                            }
                        }
                    }
                    let favorite = !pins.allSatisfy(\.isFavorite)
                    Button(LocalizedStringKey(favorite ? "Favorite" : "Unfavorite")) {
                        Task { _ = await store.batch(ids) { _, pin in pin.isFavorite = favorite } }
                    }
                    let archive = !pins.allSatisfy(\.isArchived)
                    Button(LocalizedStringKey(archive ? "Archive" : "Unarchive")) {
                        Task { _ = await store.batch(ids) { _, pin in pin.isArchived = archive } }
                    }
                    Button("Share Pins…", systemImage: "square.and.arrow.up") { sharingFiles = true }
                    ShareLink(item: pins.map(\.reference).joined(separator: "\n\n")) { Text("Share References") }
                    Button("Move to Trash", role: .destructive) {
                        trash = ids
                    }
                }
            }.disabled(ids.isEmpty).fixedSize()
        }
        .trashRequest($trash, store: store)
        .sheet(isPresented: $transferring) { LibraryTransfer(store: store, pins: pins) }
        .renamePinsSheet($renameSelection, store: store)
        .sheet(isPresented: $sharingFiles) { ShareOriginals(store: store, pins: pins) }
        .alert("New Stack", isPresented: $namingStack) {
            TextField("Stack name", text: $stackName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { group(ids, name: stackName.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .disabled(stackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || stackName.count > 80)
        }
        .sheet(isPresented: $editing) { PinEditor(store: store, pins: pins) }
        .confirmationDialog("Permanently delete \(ids.count) pins?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Permanently", role: .destructive) {
                Task {
                    for pin in pins where pin.trashedAt != nil { await store.deleteClip(pin) }
                    store.selecting = false
                }
            }
        }
    }
    func group(_ ids: [UUID], name: String?, current: Bool = false) {
        let parent = current ? Array(store.stackPath.dropLast()) : store.stackPath
        Task {
            _ = await store.batch(ids) { _, pin in
                pin.stackPath = StackGroup.change(pin.stackPath, under: parent, to: name)
            }
        }
    }

    func move(_ ids: [UUID], _ folder: String?) {
        Task { _ = await store.batch(ids) { _, pin in pin.moveToCollection(folder) } }
    }
}

#if os(macOS)
private struct SystemShareButton: NSViewRepresentable {
    let items: [Any]
    @MainActor final class Coordinator: NSObject {
        var items: [Any] = []
        var picker: NSSharingServicePicker?
        @objc func choose(_ sender: NSButton) {
            picker = NSSharingServicePicker(items: items)
            picker?.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSButton {
        NSButton(title: AppLanguage.text("More…"), target: context.coordinator, action: #selector(Coordinator.choose(_:)))
    }
    func updateNSView(_ button: NSButton, context: Context) { context.coordinator.items = items }
}
#else
private struct SystemShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif

public struct ShareOriginals: View {
    public init(store: ClipStore, pins: [Clip]) {
        self.store = store
        self.pins = pins
    }
    @State private var presenting = false
    static func accompanyingItems(_ pins: [Clip]) -> [Any] {
        var result = [Any]()
        for pin in pins where pin.trashedAt == nil && pin.media.isEmpty {
            if pin.url == Clip.clipboardTextURL, !pin.postText.isEmpty {
                result.append([pin.title, pin.postText].filter { !$0.isEmpty }.joined(separator: "\n"))
            } else if let link = WebSnapshot.link(pin) {
                result.append(link)
            }
        }
        return result
    }
    @ObservedObject var store: ClipStore
    let pins: [Clip]
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var processed = 0
    @State private var attempt = 0

    static func originals(_ pins: [Clip]) -> [ArchivedMedia] {
        var seen = Set<String>()
        return pins.filter { $0.trashedAt == nil }.flatMap(\.media)
            .filter { seen.insert($0.sha256).inserted }
    }

    public var body: some View {
        let media = Self.originals(pins)
        let extras = Self.accompanyingItems(pins)
        let items: [Any] = files.map { $0 as Any } + extras
        let ready = processed == media.count
        VStack(spacing: 16) {
            Text("Share Pins…").font(.headline)
            Text("Share original files, links and notes outside your library. Duplicate files are included once.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if ready && store.isUnlocked {
                if files.count < media.count {
                    Text("\(media.count - files.count) files unavailable. Check iCloud and try again.")
                    Button("Retry") { attempt += 1 }
                }
                if !items.isEmpty {
                    Text("\(files.count) files · \(extras.count) links and notes").font(.caption)
                    #if os(macOS)
                    HStack {
                        ForEach([NSSharingService.Name.sendViaAirDrop, .composeMessage, .composeEmail], id: \.rawValue) { name in
                            if let service = NSSharingService(named: name), service.canPerform(withItems: items) {
                                Button(service.title) { if store.isUnlocked { service.perform(withItems: items) } }
                            }
                        }
                        SystemShareButton(items: items).fixedSize()
                    }
                    #else
                    Button("Share Pins…") { presenting = true }.buttonStyle(.borderedProminent)
                        .sheet(isPresented: $presenting) { SystemShareSheet(items: items) }
                    #endif
                } else if media.isEmpty {
                    Text("No Pins Yet")
                }
            } else {
                ProgressView(value: Double(processed), total: Double(max(1, media.count))) {
                    Text("Preparing \(processed) of \(media.count)")
                }
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(24).frame(maxWidth: 420)
        #if os(macOS)
        .frame(width: 420, height: 300)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onChange(of: store.isUnlocked) { _, unlocked in if !unlocked { dismiss() } }
        .task(id: "\(attempt)-" + media.map(\.sha256).joined(separator: ",")) {
            processed = 0
            files = []
            for item in media {
                guard !Task.isCancelled, store.isUnlocked else { return }
                let file = await store.decryptedMediaTempURL(for: item)
                guard !Task.isCancelled, store.isUnlocked else { return }
                if let file { files.append(file) }
                processed += 1
            }
        }
    }
}

public struct PinEditor: View {
    public enum Field: Hashable { case tags, author, url, notes, urlLinks }
    private let initialField: Field?
    @FocusState private var focus: Field?
    @State private var source = ""
    @State private var renameFiles = false
    private var webPin: Bool {
        guard pins.count == 1, let value = pins.first?.url, !value.hasPrefix("https://clipboard.local/"), let url = URL(string: value) else { return false }
        return ["http","https"].contains(url.scheme?.lowercased() ?? "")
    }
    @ObservedObject var store: ClipStore
    let pins: [Clip]
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var tags = ""
    @State private var author = ""
    @State private var context = ""
    @State private var links = ""
    @State private var notes = ""
    @State private var saving = false
    @State private var error = ""
    public init(store: ClipStore, pins: [Clip], focus: Field? = nil) {
        self.initialField = focus
        self.store = store
        self.pins = pins
        if pins.count == 1, let pin = pins.first {
            _source = State(initialValue: pin.url)
            _title = State(initialValue: pin.title)
            _tags = State(initialValue: pin.tags.joined(separator: ", "))
            _author = State(initialValue: pin.uploaderDisplayName ?? "")
            _context = State(initialValue: pin.context ?? "")
            _links = State(initialValue: pin.sourceLinks?.joined(separator: "\n") ?? "")
            _notes = State(initialValue: pin.notes)
        }
    }
    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(pins.count == 1 ? "Title" : "Name prefix", text: $title)
                    if pins.contains(where: { !$0.media.isEmpty }) {
                        Toggle("Use title for attachment filenames", isOn: $renameFiles)
                    }
                    TextField("Author", text: $author).focused($focus, equals: .author)
                    TextField("Tags, separated by commas", text: $tags).focused($focus, equals: .tags)
                    TextField("Context", text: $context, axis: .vertical)
                    if pins.count == 1 {
                        if webPin { TextField("Original URL", text: $source).focused($focus, equals: .url) }
                        TextField("Notes", text: $notes, axis: .vertical).focused($focus, equals: .notes)
                        TextField("Source links, one per line", text: $links, axis: .vertical)
                            .focused($focus, equals: webPin ? .urlLinks : .url)
                    }
                } footer: {
                    if pins.count > 1 { Text("Names are numbered in gallery order. Tags are added to existing tags. Leave fields blank to keep current values.") }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped)
            .onAppear { focus = initialField }
            .navigationTitle(pins.count == 1 ? "Edit Pin" : "Edit \(pins.count) Pins")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(saving || pins.isEmpty) }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 440)
        #endif
    }
    func save() {
        let urls = links.split(whereSeparator: \.isWhitespace).map(String.init)
        let original = webPin ? source.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        guard (urls + [original].compactMap { $0 }).allSatisfy({ value in
            guard let url = URL(string: value), url.host?.isEmpty == false, url.user == nil, url.password == nil else { return false }
            return ["http","https"].contains(url.scheme?.lowercased() ?? "")
        }) else { error = "Use full web addresses starting with https:// or http://."; return }
        let newTags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let ids = pins.map(\.id), single = pins.count == 1
        let rename = renameFiles
        let name = title, by = author, detail = context, note = notes
        if rename && (try? BatchRename.preview(name, pins: pins)) == nil {
            error = "Use a short name without path separators."
            return
        }
        saving = true
        Task {
            let ok = await store.batch(ids) { index, pin in
                if single {
                    pin.title = name
                    if let original { pin.url = original }
                    pin.tags = []
                    pin.sourceLinks = urls
                    pin.notes = note
                } else if !name.isEmpty { pin.title = name + String(format: " %03d", index + 1) }
                if rename { try BatchRename.apply(name, to: &pin, index: index, count: ids.count) }
                if single || !by.isEmpty { pin.uploaderDisplayName = by }
                if single || !detail.isEmpty { pin.context = detail }
                for tag in newTags where !pin.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { pin.tags.append(tag) }
            }
            saving = false
            if ok { dismiss() } else { error = store.lastError ?? "The library changed. Please try again." }
        }
    }
}

public struct RecentSearchMenu: View {
    @ObservedObject var store: ClipStore
    let select: (String) -> Void

    public init(store: ClipStore, select: @escaping (String) -> Void) {
        self.store = store
        self.select = select
    }

    public var body: some View {
        if store.isUnlocked, !store.recentSearches.isEmpty {
            Menu("Recent Searches", systemImage: "clock.arrow.circlepath") {
                ForEach(store.recentSearches, id: \.self) { term in
                    Button(term) {
                        select(term)
                        Task { await store.recordSearch(term) }
                    }
                }
                Divider()
                Button("Clear Recent Searches", role: .destructive) {
                    Task { await store.clearRecentSearches() }
                }
            }
        }
    }
}

struct LibraryCommands: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool
    @AppStorage("galleryCaptions") private var captions = true
    @AppStorage("showCollectionBar") private var collections = true
    @State private var highlighted = 0
    @State private var tagNames = [String]()
    @Binding var requested: UUID?
    @Binding var queuedShare: Bool
    @State private var hits = [SearchIndex.QuickMatch]()
    @State private var matchedQuery = ""

    struct Action: Identifiable {
        let title: String
        let symbol: String
        let detail: String
        let run: @MainActor () -> Void
        var id: String { symbol + "/" + title }
        init(_ title: String, _ symbol: String, detail: String = "", _ run: @escaping @MainActor () -> Void) {
            self.title = title; self.symbol = symbol; self.detail = detail; self.run = run
        }
    }

    func browse(_ filter: ClipFilter, folder: String? = nil, search: String = "") {
        store.selectedFilter = filter
        store.selectedFolder = folder
        store.searchQuery = search
        Task { try? await store.reloadSearchResults() }
    }
    var actions: [Action] {
        var result = store.recentSearches.map { term in
            Action(term, "clock.arrow.circlepath", detail: AppLanguage.text("Recent Searches")) {
                browse(.all, search: term)
                Task { await store.recordSearch(term) }
            }
        }
        result += [
            Action("Select Pins", "checkmark.circle") { store.selecting = true },
            Action("Select All Results", "checkmark.square") {
                store.selecting = true; store.selection = Set(store.clips.map(\.id))
            },
            Action("Find Duplicates", "square.on.square") { browse(.all, search: "is:duplicate") },
            Action("Toggle Captions", "text.below.photo") { captions.toggle() },
            Action("Toggle Sidebar", "sidebar.left") { store.showsSidebar.toggle() },
            Action("Toggle Collection Bar", "folder") { collections.toggle() }
        ]
        if !store.selection.isEmpty && store.selectedFilter != .trash {
            result.insert(Action(AppLanguage.text("Share Pins…"), "square.and.arrow.up") { queuedShare = true }, at: 0)
        }
        for filter in ClipFilter.allCases {
            result.append(Action("Show " + filter.localizedTitle, "line.3.horizontal.decrease.circle") { browse(filter) })
        }
        for mode in SortMode.browseModes {
            result.append(Action("Sort by " + mode.title, mode.systemImage) { store.setSortMode(mode) })
        }
        for name in store.searches.keys.sorted() {
            result.append(Action(name, "sparkles") { browse(.all, search: store.searches[name] ?? "") })
        }
        for folder in store.folders {
            result.append(Action(folder, "folder") { browse(.all, folder: folder) })
        }
        if !query.isEmpty {
            for name in store.tagFolders.groups.keys.sorted() {
                result.append(Action(name, "folder.badge.plus") { browse(.all, search: TagFolders.query(name, group: true)) })
            }
            for tag in tagNames.lazy.filter({ $0.localizedCaseInsensitiveContains(self.query) }).prefix(80) {
                result.append(Action(tag, "tag") { browse(.all, search: TagFolders.query(tag, group: false)) })
            }
            result = result.filter { $0.title.localizedCaseInsensitiveContains(query) }
            if matchedQuery == query {
                for pin in hits {
                    let submitted = query
                    result.append(Action(pin.title, "pin", detail: pin.detail) {
                        requested = pin.id
                        Task { await store.recordSearch(submitted) }
                    })
                }
            }
            let submitted = query
            result.append(Action("Search for “" + submitted + "”", "magnifyingglass") {
                browse(.all, search: submitted)
                Task { await store.recordSearch(submitted) }
            })
        }
        return result
    }
    var body: some View {
        let items = actions
        VStack {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Find a pin, action or collection", text: $query).focused($focused)
                    .textFieldStyle(.plain)
                    .onSubmit { if items.indices.contains(highlighted) { items[highlighted].run(); dismiss() } }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items.indices, id: \.self) { index in
                            let item = items[index]
                            Button { item.run(); dismiss() } label: {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: item.title).lineLimit(1)
                                        if !item.detail.isEmpty {
                                            Text(verbatim: item.detail).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                } icon: { Image(systemName: item.symbol) }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10).contentShape(Rectangle())
                                    .background(highlighted == index ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }.onChange(of: highlighted) { _, value in proxy.scrollTo(value) }
            }
        }
        .onAppear { focused = true }
        .task { tagNames = (await store.tagCounts()).labels.values.sorted() }
        .task(id: query) {
            let input = query
            guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                matchedQuery = ""
                hits = []
                return
            }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let pins = await store.quickMatches(input)
            guard !Task.isCancelled, query == input else { return }
            hits = pins
            matchedQuery = input
        }
        .onChange(of: query) { _, _ in highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(items.count - 1, highlighted + 1); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(0, highlighted - 1); return .handled }
        .padding(8)
        #if os(macOS)
        .frame(width: 480, height: 450)
        #endif
    }
}
