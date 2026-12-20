// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

public enum CollectionDrag: Codable, Transferable {
    case pin(UUID)
    case pins(Set<UUID>)
    case collection(String)
    case folders(Set<String>)
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "org.mypins.collection-item"))
    }
}

enum CollectionTree {
    static func moving(_ source: String, onto target: String, in paths: [String]) -> [String]? {
        func parent(_ path: String) -> [Substring] { Array(path.split(separator: "/").dropLast()) }
        guard source != target, parent(source) == parent(target),
              let from = paths.firstIndex(of: source), let to = paths.firstIndex(of: target) else { return nil }
        let moved = paths.filter { $0 == source || $0.hasPrefix(source + "/") }
        var rest = paths.filter { $0 != source && !$0.hasPrefix(source + "/") }
        guard let start = rest.firstIndex(of: target) else { return nil }
        let end = rest.lastIndex { $0 == target || $0.hasPrefix(target + "/") } ?? start
        rest.insert(contentsOf: moved, at: from < to ? end + 1 : start)
        return rest
    }

    static func ordered(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var children = [String: [String]]()
        for name in names where !name.isEmpty {
            var parent = ""
            for part in name.split(separator: "/", omittingEmptySubsequences: false) {
                let path = parent.isEmpty ? String(part) : parent + "/" + part
                if !path.isEmpty, seen.insert(path).inserted { children[parent, default: []].append(path) }
                parent = path
            }
            if seen.insert(name).inserted { children["", default: []].append(name) }
        }
        var result = [String]()
        var stack = Array((children[""] ?? []).reversed())
        while let item = stack.popLast() {
            result.append(item)
            stack.append(contentsOf: (children[item] ?? []).reversed())
        }
        return result
    }
}

public struct CollectionBar: View {
    @ObservedObject var store: ClipStore
    @AppStorage("showCollectionBar") private var expanded = true
    @State private var inspecting = false
    @State private var creating = false
    @State private var name = ""
    @State private var parent: String?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    private let openPin: (Clip) -> Void
    private let sync: (() -> Void)?
    public init(store: ClipStore, sync: (() -> Void)? = nil, openPin: @escaping (Clip) -> Void) {
        self.sync = sync
        self.store = store
        self.openPin = openPin
    }

    private func select(_ folder: String?, inbox: Bool = false) {
        if !store.stackPath.isEmpty { store.showStack([]) }
        store.selectedFolder = folder
        store.selectedFilter = inbox ? .inbox : .all
        Task { try? await store.reloadSearchResults() }
    }

    private func create(_ parent: String?) {
        self.parent = parent
        name = ""
        creating = true
    }

    private func chip(_ title: String, folder: String?, inbox: Bool = false) -> some View {
        let chosen = store.selectedFolder == folder && (inbox ? store.selectedFilter == .inbox : store.selectedFilter == .all)
        return Button { select(folder, inbox: inbox) } label: {
            Label(title, systemImage: inbox ? "tray" : folder == nil ? "square.grid.2x2" : "folder")
                .font(.callout).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 6)
                .background(chosen ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08), in: Capsule())
        }.buttonStyle(.plain)
        .dropDestination(for: CollectionDrag.self) { values, _ in
            guard let value = values.first else { return false }
            if let folder, case let .collection(source) = value,
               let order = CollectionTree.moving(source, onto: folder, in: store.folders) {
                Task { await store.saveCollections(order) }
                return true
            }
            if folder != nil || inbox, case .pins(let ids) = value {
                return store.dropSelection(ids, into: folder)
            }
            guard folder != nil || inbox, case let .pin(id) = value,
                  let clip = store.clips.first(where: { $0.id == id }) else { return false }
            Task { await store.moveClip(clip, toFolder: folder) }
            return true
        }
    }

    public var body: some View {
        HStack(spacing: 6) {
            if store.selecting {
                BatchBar(store: store)
            } else if let sync {
                Menu {
                    Button("Collections", systemImage: "sidebar.left") { store.showsSidebar.toggle() }
                    Button("All", systemImage: "square.grid.2x2") { select(nil) }
                    Button("Inbox", systemImage: "tray") { select(nil, inbox: true) }
                    if !store.folders.isEmpty {
                        Picker("Collection", selection: Binding(get: { store.selectedFolder }, set: { select($0) })) {
                            Text("All Folders").tag(nil as String?)
                            ForEach(store.folders, id: \.self) { folder in Text(folder).tag(Optional(folder)) }
                        }.pickerStyle(.menu)
                    }
                    Button("New Collection", systemImage: "folder.badge.plus") { create(nil) }
                    StackPicker(store: store)
                    if store.similarPin != nil {
                        Button("Clear Similarity Sort", systemImage: "xmark.circle") { store.rankSimilar(to: nil) }
                    }
                    Divider()
                    Button("Info", systemImage: "info.circle") { inspecting = true }
                    Button("Sync", systemImage: "icloud", action: sync)
                } label: {
                    Image(systemName: store.selectedFolder != nil ? "folder.fill" : store.selectedFilter == .inbox ? "tray.fill" : "sidebar.left")
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Collections")
                .accessibilityValue(Text(store.selectedFolder ?? store.selectedFilter.localizedTitle))
                LibraryTools(store: store, openPin: openPin)
                    .frame(width: 40, height: 44)
            } else {
            Button("Collections", systemImage: store.showsSidebar ? "sidebar.left" : "sidebar.leading") { store.showsSidebar.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .help("Toggle collection sidebar")
                .contextMenu { Toggle("Show Collection Bar", isOn: $expanded) }
            if store.similarPin != nil {
                Button("Clear Similarity Sort", systemImage: "xmark.circle.fill") { store.rankSimilar(to: nil) }
                    .labelStyle(.iconOnly).help("Clear Similarity Sort")
            }
            StackPicker(store: store)
            if expanded && !store.showsSidebar {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        chip("All", folder: nil)
                        chip("Inbox", folder: nil, inbox: true)
                        ForEach(store.folders, id: \.self) { folder in
                            chip(folder.replacingOccurrences(of: "/", with: " › "), folder: folder)
                                .draggable(CollectionDrag.collection(folder))
                                .contextMenu {
                                    Button("New Subcollection") { create(folder) }
                                    Button("Move to Front") { Task { await store.saveCollections([folder] + store.folders) } }
                                }
                        }
                    }
                }
                Button("New Collection", systemImage: "folder.badge.plus") { create(nil) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            } else {
                Text(store.selectedFolder ?? store.selectedFilter.localizedTitle).lineLimit(1).font(.caption)
                Spacer()
            }
            LibraryTools(store: store, openPin: openPin)
            }
            if sync == nil {
                Button("Info", systemImage: "info.circle") { inspecting = true }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Info")
            }
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { sizeClass == .compact && store.showsSidebar }, set: { store.showsSidebar = $0 })) {
            NavigationStack {
                LibrarySidebar(store: store, compact: true)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Close") { store.showsSidebar = false } }
                    }
            }
        }
        #endif
        .background {
            // These shortcuts are local to a visible library, including when its sidebar is closed.
            HStack(spacing: 0) {
                ForEach(ClipFilter.allCases) { filter in
                    if let index = ClipFilter.allCases.firstIndex(of: filter), index < 9 {
                        Button(filter.localizedTitle) {
                            store.openLibraryFilter(filter)
                            #if os(iOS)
                            store.showsSidebar = false
                            #endif
                        }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                    }
                }
            }.frame(width: 0, height: 0).clipped().opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .sheet(isPresented: $inspecting) { SelectionInfo(store: store) }
        .padding(.horizontal, sync == nil ? 14 : 0).padding(.vertical, sync == nil ? 4 : 0)
        .alert(parent.map { "New collection in " + $0 } ?? "New Collection", isPresented: $creating) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let title = (parent.map { $0 + "/" } ?? "") + name.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { await store.saveCollections(store.folders + [title]) }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.contains("/"))
        }
    }
}

extension Clip {
    mutating func removeMemberships(_ folders: Set<String>) {
        let remaining = paths.filter { path in !folders.contains { path == $0 || path.hasPrefix($0 + "/") } }
        folder = remaining.first
        additionalFolders = remaining.count > 1 ? Array(remaining.dropFirst()) : nil
    }

    mutating func moveToCollection(_ target: String?) {
        folder = target
        additionalFolders = nil
        if trashedAt != nil {
            trashedAt = nil
            isArchived = false
        }
    }
}

extension ClipStore {
    func dropSelection(_ ids: Set<UUID>, into target: String?) -> Bool {
        guard selecting, !ids.isEmpty, ids.isSubset(of: selection), ids.isSubset(of: Set(clips.map(\.id))) else { return false }
        Task { _ = await batch(Array(ids)) { _, pin in pin.moveToCollection(target) } }
        return true
    }
}

public struct MembershipMenu: View {
    @ObservedObject var store: ClipStore
    let clip: Clip
    public init(store: ClipStore, clip: Clip) { self.store = store; self.clip = clip }
    public var body: some View {
        Menu("Collections", systemImage: "folder.badge.plus") {
            ForEach(store.folders, id: \.self) { name in
                let included = clip.paths.contains(name)
                Button(name, systemImage: included ? "checkmark" : "folder") {
                    Task {
                        await store.editClip(id: clip.id) { pin in
                            if included {
                                let remaining = pin.paths.filter { $0 != name }
                                pin.folder = remaining.first
                                pin.additionalFolders = remaining.count > 1 ? Array(remaining.dropFirst()) : nil
                            } else if pin.folder == nil { pin.folder = name }
                            else if !pin.paths.contains(name) { pin.additionalFolders = (pin.additionalFolders ?? []) + [name] }
                        }
                    }
                }
            }
        }
        if !store.folderSelection.isEmpty {
            Button("Remove from Current Collections", systemImage: "folder.badge.minus") {
                let paths = store.folderSelection
                Task { await store.editClip(id: clip.id) { $0.removeMemberships(paths) } }
            }
        }
    }
}

public extension View {
    func mobileCollectionActions(_ clip: Clip, store: ClipStore) -> some View {
        modifier(MobilePinActions(store: store, clip: clip))
    }
}

private struct MobilePinActions: ViewModifier {
    @ObservedObject var store: ClipStore
    let clip: Clip
    @State private var transfer: [Clip]?
    @State private var captureWebsite = false
    @State private var sharingPin = false
    @State private var renameSelection = [Clip]()

    func body(content: Content) -> some View {
        content.contextMenu {
            LinkCardMenu(clip: clip, store: store, capture: $captureWebsite)
            if clip.trashedAt == nil {
                Button("Rename", systemImage: "text.cursor") { renameSelection = store.transferSelection(for: clip) }
                Button("Transfer to Library…", systemImage: "folder.badge.arrow.forward") {
                    transfer = store.transferSelection(for: clip)
                }.disabled(store.isBusy)
            }
            if !clip.media.isEmpty {
                Button("Refresh Thumbnail", systemImage: "arrow.clockwise") { store.refreshThumbnail(clip) }
            }
            Menu("Tags", systemImage: "tag") {
                let names = Array(Set(store.clips.flatMap(\.tags) + (clip.visual?.labels ?? []))).sorted()
                ForEach(names, id: \.self) { name in
                    Button(name, systemImage: clip.tags.contains(name) ? "checkmark" : "tag") {
                        Task {
                            await store.editClip(id: clip.id) { pin in
                                if let index = pin.tags.firstIndex(of: name) { pin.tags.remove(at: index) }
                                else { pin.tags.append(name) }
                            }
                        }
                    }
                }
                if names.isEmpty { Text("Add tags in Edit Pin") }
            }
            Button("Share Pins…", systemImage: "square.and.arrow.up") { sharingPin = true }
            ShareLink(item: clip.reference) { Label("Share Reference", systemImage: "square.and.arrow.up") }
            if clip.visual != nil {
                Button("Show Similar Images First", systemImage: "photo.stack") { store.rankSimilar(to: clip) }
            }
            Button(LocalizedStringKey(clip.isFavorite ? "Remove Favorite" : "Favorite"), systemImage: "heart") {
                Task { await store.toggleFavorite(clip) }
            }
            if !store.folders.isEmpty && clip.trashedAt == nil { MembershipMenu(store: store, clip: clip) }
            Menu("Move to Collection", systemImage: "folder") {
                Button("Inbox") { Task { await store.moveClip(clip, toFolder: nil) } }
                ForEach(store.folders, id: \.self) { name in
                    Button(name) { Task { await store.moveClip(clip, toFolder: name) } }
                }
            }
        }.pinTransferSheet($transfer, store: store)
        .renamePinsSheet($renameSelection, store: store)
        .sheet(isPresented: $sharingPin) { ShareOriginals(store: store, pins: [clip]) }
        .snapshotConfirmation($captureWebsite, clip: clip, store: store)
    }
}
