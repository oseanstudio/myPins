// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

enum SidebarRow: Hashable {
    case filter(ClipFilter), source(PinSource), tag(String), tagGroup(String), folder(String)

    static func step(from current: Self, down: Bool, sources: [PinSource], paths: [String],
                     tags: [Self] = [], extending: Bool = false) -> Self {
        var rows = ClipFilter.allCases.map(Self.filter)
        rows += sources.map(Self.source)
        rows += tags
        rows += paths.map(Self.folder)
        guard let index = rows.firstIndex(of: current) else { return .filter(.all) }
        let next = index + (down ? 1 : -1)
        guard rows.indices.contains(next) else { return current }
        if extending, case .folder = current, case .folder = rows[next] { return rows[next] }
        return extending ? current : rows[next]
    }
}

public struct LibrarySidebar: View {
    @ObservedObject var store: ClipStore
    let compact: Bool
    private let importDrop: (([NSItemProvider], String) -> Bool)?
    @AppStorage("collectionSidebarWidth") private var width = 238.0
    @GestureState private var resize: CGFloat = 0
    @AppStorage("sidebarAlphabetical") private var alphabetical = false
    @AppStorage("sidebarIncludesSources") private var includesSources = true
    @AppStorage("sidebarIncludesCollections") private var includesCollections = true
    @AppStorage("sidebarSources") private var showSources = true
    @AppStorage("sidebarCollections") private var showCollections = true
    @AppStorage("sidebarIncludesTags") private var includesTags = true
    @AppStorage("sidebarTags") private var showTags = false
    @AppStorage("frequentTagsFirst") private var frequentTags = false
    @State private var managingTags = false
    @State private var collapsed = Set<String>()
    @State private var selecting = false
    @State private var anchor: String?
    @State private var editing = false
    @State private var renaming = false
    @State private var parent = ""
    @State private var name = ""
    @State private var removing = false
    @State private var pending = Set<String>()
    @State private var trashDrop = [UUID]()
    @State private var transfer: EncryptedVault.BranchTransfer?
    @FocusState private var focused: Bool

    public init(store: ClipStore, compact: Bool = false, importDrop: (([NSItemProvider], String) -> Bool)? = nil) {
        self.store = store
        self.compact = compact
        self.importDrop = importDrop
    }

    private var visible: [String] {
        guard includesCollections && showCollections else { return [] }
        let rows = alphabetical ? CollectionTree.ordered(store.folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }) : store.folders
        return rows.filter { path in !collapsed.contains { path.hasPrefix($0 + "/") } }
    }

    private func select(_ paths: Set<String>, focus: String?, filter: ClipFilter = .all) {
        switch selectedRow {
        case .source, .tag, .tagGroup: store.searchQuery = ""
        default: break
        }
        if !store.stackPath.isEmpty { store.showStack([]) }
        store.selectedFilter = filter
        store.selectedFolder = focus
        store.folderSelection = paths
        focused = true
        Task { try? await store.reloadSearchResults() }
    }

    private func choose(_ path: String, extend: Bool = false, toggle: Bool = false) {
        var paths: Set<String> = [path]
        let rows = visible
        if extend, let anchor, let a = rows.firstIndex(of: anchor), let b = rows.firstIndex(of: path) {
            paths = Set(rows[min(a,b)...max(a,b)])
        } else {
            anchor = path
            if toggle {
                paths = store.folderSelection
                if !paths.insert(path).inserted { paths.remove(path) }
            }
        }
        select(paths, focus: paths.contains(path) ? path : rows.first(where: paths.contains) ?? paths.first)
        if compact && !selecting { store.showsSidebar = false }
    }

    private func tap(_ path: String) {
        #if os(macOS)
        choose(path, extend: NSEvent.modifierFlags.contains(.shift), toggle: selecting || NSEvent.modifierFlags.contains(.command))
        #else
        choose(path, toggle: selecting)
        #endif
    }

    private func edit(_ path: String, rename: Bool = false) {
        parent = path
        renaming = rename
        name = rename ? String(path.split(separator: "/").last ?? "") : ""
        editing = true
    }

    private func change(_ action: CollectionChange, _ paths: Set<String>) {
        Task { await store.changeCollections(action, selected: paths) }
    }

    private func droppedPins(_ values: [CollectionDrag]) -> Set<UUID>? {
        guard let ids = CollectionDrag.combinedPinIDs(values), ids.isSubset(of: Set(store.clips.map(\.id))) else {
            return nil
        }
        if values.count > 1 || values.contains(where: { if case .pins = $0 { return true }; return false }) {
            guard store.selecting, ids.isSubset(of: store.selection) else { return nil }
        }
        return ids
    }

    private func dropOnTag(_ values: [CollectionDrag], name: String) -> Bool {
        guard let tag = store.sidebarCounts.tagNames[name], let ids = droppedPins(values) else { return false }
        Task {
            _ = await store.batch(Array(ids)) { _, pin in
                if pin.trashedAt == nil, !pin.tags.contains(where: { $0.lowercased() == name }) {
                    pin.tags.append(tag)
                }
            }
        }
        return true
    }

    private func dropOnFilter(_ values: [CollectionDrag], filter: ClipFilter) -> Bool {
        guard ![ClipFilter.colors, .links, .notes, .withMedia].contains(filter),
              let ids = droppedPins(values) else { return false }
        if filter == .trash {
            trashDrop = Array(ids)
            return true
        }
        Task {
            _ = await store.batch(Array(ids)) { _, pin in
                switch filter {
                case .inbox: pin.moveToCollection(nil); pin.isArchived = false
                case .archived: pin.trashedAt = nil; pin.isArchived = true
                case .favorites: pin.trashedAt = nil; pin.isArchived = false; pin.isFavorite = true
                case .all: pin.trashedAt = nil; pin.isArchived = false
                default: break
                }
            }
        }
        return true
    }

    private func accept(_ values: [CollectionDrag], at path: String, before: Bool = false) -> Bool {
        guard let first = values.first else { return false }
        if values.count > 1 {
            guard !before, !path.isEmpty, let ids = droppedPins(values) else { return false }
            return store.dropSelection(ids, into: path)
        }
        let paths: Set<String>
        switch first {
        case .collection(let source): paths = [source]
        case .folders(let sources): paths = sources
        case .pins(let ids): return !before && !path.isEmpty && store.dropSelection(ids, into: path)
        case .pin(let id):
            guard !before, !path.isEmpty, let pin = store.clips.first(where: { $0.id == id }) else { return false }
            Task { await store.moveClip(pin, toFolder: path) }
            return true
        }
        if before && alphabetical { alphabetical = false }
        let action: CollectionChange = before ? .before(path) : .move(path)
        guard (try? action.plan(paths, paths: store.folders)) != nil else { return false }
        collapsed.remove(path)
        change(action, paths)
        return true
    }

    @ViewBuilder private func actions(_ paths: Set<String>) -> some View {
        if paths.count == 1, let path = paths.first {
            Button("New Subcollection", systemImage: "folder.badge.plus") { edit(path) }
            Button("Duplicate Collection", systemImage: "plus.square.on.square") { change(.duplicate, paths) }
            Button("Rename", systemImage: "pencil") { edit(path, rename: true) }
        }
        Menu("Move to", systemImage: "folder") {
            Button("Top Level") { change(.move(""), paths) }
            ForEach(store.folders, id: \.self) { destination in
                if !paths.contains(where: { destination == $0 || destination.hasPrefix($0 + "/") }) {
                    Button(destination) { change(.move(destination), paths) }
                }
            }
        }
        Button("Transfer to Library…", systemImage: "folder.badge.arrow.forward") {
            Task { transfer = await store.prepareTransfer(paths) }
        }.disabled(store.isBusy)
        Button("Copy References for Agent", systemImage: "doc.on.doc") {
            Task { await store.copyCollectionReferences(paths) }
        }
        Button("Archive Pins", systemImage: "archivebox") { change(.archive, paths) }
        Button("Remove Collections", systemImage: "trash", role: .destructive) {
            pending = paths
            removing = true
        }
    }

    @ViewBuilder
    private func collectionDropSurface(_ row: some View, path: String) -> some View {
        if let importDrop {
            row.onDrop(of: [CollectionDrag.contentType, .folder, .image, .fileURL, .url, .text, .data],
                       isTargeted: nil) { providers in
                let internalProviders = providers.filter {
                    $0.hasItemConformingToTypeIdentifier(CollectionDrag.contentType.identifier)
                }
                guard !internalProviders.isEmpty else { return importDrop(providers, path) }
                let count = internalProviders.count
                let (results, channel) = AsyncStream<CollectionDrag?>.makeStream()
                for provider in internalProviders {
                    _ = provider.loadTransferable(type: CollectionDrag.self) { result in
                        channel.yield(try? result.get())
                    }
                }
                Task { @MainActor in
                    var remaining = count
                    var values = [CollectionDrag]()
                    for await value in results {
                        if let value { values.append(value) }
                        remaining -= 1
                        if remaining == 0 { break }
                    }
                    channel.finish()
                    if values.count == count { _ = accept(values, at: path) }
                }
                return true
            }
        } else {
            row.dropDestination(for: CollectionDrag.self) { values, _ in accept(values, at: path) }
        }
    }

    private func row(_ path: String, branch: Bool) -> some View {
        let selected = store.folderSelection.contains(path)
        let sources: Set<String> = selected ? store.folderSelection : [path]
        let components = path.split(separator: "/")
        let title = String(components.last ?? "")
        let surface = HStack(spacing: 4) {
            if branch {
                Button {
                    if !collapsed.insert(path).inserted { collapsed.remove(path) }
                } label: {
                    Image(systemName: collapsed.contains(path) ? "chevron.right" : "chevron.down")
                        .font(.caption.bold()).frame(width: 18, height: 28).contentShape(Rectangle())
                }.accessibilityLabel(LocalizedStringKey(collapsed.contains(path) ? "Expand" : "Collapse"))
            } else { Color.clear.frame(width: 18, height: 1) }
            Button { tap(path) } label: {
                HStack {
                Label(title, systemImage: selecting ? (selected ? "checkmark.circle.fill" : "circle") : "folder")
                    .lineLimit(1).frame(maxWidth: .infinity, minHeight: compact ? 44 : 32, alignment: .leading)
                counter(store.sidebarCounts.paths[path])
                }.contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, CGFloat(min(6, max(0, components.count - 1))) * 13)
        .background(selected ? Color.accentColor.opacity(0.19) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .contextMenu { actions(sources) }
        .draggable(CollectionDrag.folders(sources))
        return collectionDropSurface(surface, path: path)
        .overlay(alignment: .top) {
            Color.clear.frame(height: 5).contentShape(Rectangle())
                .dropDestination(for: CollectionDrag.self) { values, _ in accept(values, at: path, before: true) }
        }
        .help(path)
    }

    private var selectedRow: SidebarRow {
        if let path = store.selectedFolder { return .folder(path) }
        if let source = PinSource.allCases.first(where: { $0.query == store.searchQuery }) { return .source(source) }
        for (prefix, makeRow) in [("taggroup:", SidebarRow.tagGroup), ("tag:", SidebarRow.tag)] {
            if store.searchQuery.hasPrefix(prefix),
               let name = String(store.searchQuery.dropFirst(prefix.count)).removingPercentEncoding {
                return makeRow(name)
            }
        }
        return .filter(store.selectedFilter)
    }

    private func key(_ event: KeyPress) -> KeyPress.Result {
        let rows = visible
        let current = store.selectedFolder
        let index = current.flatMap { rows.firstIndex(of: $0) } ?? -1
        if event.key == .upArrow || event.key == .downArrow {
            let sources = includesSources && showSources ? PinSource.allCases.filter { store.sidebarCounts.sources[$0] != nil } : []
            let extend = event.modifiers.contains(.shift)
            let next = SidebarRow.step(from: selectedRow, down: event.key == .downArrow, sources: sources,
                                       paths: rows, tags: tagRows, extending: extend)
            guard next != selectedRow else { return .handled }
            switch next {
            case let .filter(filter): select([], focus: nil, filter: filter)
            case let .source(source):
                select([], focus: nil)
                store.searchQuery = source.query
            case let .tag(name): openTag(name, group: false)
            case let .tagGroup(name): openTag(name, group: true)
            case let .folder(path): choose(path, extend: extend)
            }
        } else if let current, index >= 0 {
            let child = index + 1 < rows.count && rows[index + 1].hasPrefix(current + "/")
            if event.key == .rightArrow {
                if collapsed.remove(current) == nil && child { choose(rows[index+1]) }
            } else if child { collapsed.insert(current) }
            else if let slash = current.lastIndex(of: "/") { choose(String(current[..<slash])) }
        }
        return .handled
    }

    private func counter(_ value: Int?) -> some View {
        Text(String(value ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.trailing, 6)
    }

    @ViewBuilder private var sourceRows: some View {
        if !store.sidebarCounts.sources.isEmpty {
            DisclosureGroup("Sources", isExpanded: $showSources) {
                ForEach(PinSource.allCases, id: \.self) { source in
                    if let count = store.sidebarCounts.sources[source] {
                        Button {
                            select([], focus: nil)
                            store.searchQuery = source.query
                            if compact { store.showsSidebar = false }
                        } label: {
                            HStack {
                                Label(source.rawValue, systemImage: "globe")
                                Spacer()
                                counter(count)
                            }
                            .padding(.leading, 8).frame(minHeight: compact ? 44 : 32)
                            .background(store.searchQuery == source.query ? Color.accentColor.opacity(0.19) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(SidebarRow.source(source))
                    }
                }
            }.padding(.vertical, 4)
        }
    }

    private var tagRows: [SidebarRow] {
        guard includesTags, showTags else { return [] }
        let counts = store.sidebarCounts.tags
        let groups = store.tagFolders.groups
        let order = counts.keys.sorted { left, right in
            let a = counts[left, default: 0], b = counts[right, default: 0]
            if frequentTags && a != b { return a > b }
            let comparison = left.localizedStandardCompare(right)
            return comparison == .orderedSame ? left < right : comparison == .orderedAscending
        }
        var membership = [String:String]()
        let groupNames = groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for name in groupNames {
            for tag in groups[name] ?? [] { membership[tag] = name }
        }
        let byGroup = Dictionary(grouping: order) { membership[$0] }
        var rows = [SidebarRow]()
        for name in groupNames {
            rows.append(.tagGroup(name))
            rows += (byGroup[name] ?? []).map(SidebarRow.tag)
        }
        rows += (byGroup[nil] ?? []).map(SidebarRow.tag)
        return rows
    }

    private func openTag(_ name: String, group: Bool) {
        select([], focus: nil)
        store.searchQuery = TagFolders.query(name, group: group)
        if compact { store.showsSidebar = false }
    }

    private func tagRow(_ row: SidebarRow) -> some View {
        let name: String
        let group: Bool
        if case .tagGroup(let title) = row { name = title; group = true }
        else if case .tag(let title) = row { name = title; group = false }
        else { name = ""; group = false }
        return Button {
            openTag(name, group: group)
        } label: {
            HStack {
                Label(group ? name : store.sidebarCounts.tagNames[name] ?? name, systemImage: group ? "folder" : "tag")
                    .lineLimit(1)
                Spacer()
                if !group { counter(store.sidebarCounts.tags[name]) }
            }
            .padding(.leading, group ? 8 : 16)
            .frame(minHeight: compact ? 44 : 32)
            .background(selectedRow == row ? Color.accentColor.opacity(0.19) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: CollectionDrag.self) { values, _ in
            !group && dropOnTag(values, name: name)
        }
        .id(row)
    }

    public var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Library").font(.headline)
                Spacer()
                Button(LocalizedStringKey(selecting ? "Done" : "Select")) { selecting.toggle() }
                if !store.folderSelection.isEmpty {
                    Menu { actions(store.folderSelection) } label: { Image(systemName: "ellipsis.circle") }
                        .fixedSize()
                } else {
                    Button("New Collection", systemImage: "folder.badge.plus") { edit("") }.labelStyle(.iconOnly)
                }
            }.buttonStyle(.borderless)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(ClipFilter.allCases) { filter in
                            Button {
                                select([], focus: nil, filter: filter)
                                if compact { store.showsSidebar = false }
                            } label: {
                                let icons: [ClipFilter:String] = [.all:"square.grid.2x2", .inbox:"tray", .favorites:"heart", .links:"link", .notes:"note.text", .colors:"paintpalette", .withMedia:"photo.on.rectangle", .archived:"archivebox", .trash:"trash"]
                                HStack {
                                    Label(filter.localizedTitle, systemImage: icons[filter] ?? "folder")
                                    Spacer()
                                    counter(store.sidebarCounts.filters[filter])
                                }
                                    .padding(.leading, 8).frame(maxWidth: .infinity, minHeight: compact ? 44 : 32, alignment: .leading)
                                    .background(store.selectedFolder == nil && store.selectedFilter == filter && !store.searchQuery.hasPrefix("source:") ? Color.accentColor.opacity(0.19) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .id(SidebarRow.filter(filter))
                            .dropDestination(for: CollectionDrag.self) { values, _ in dropOnFilter(values, filter: filter) }
                        }
                        Divider().padding(.vertical, 4)
                        if includesSources {
                            sourceRows.contextMenu { Button("Hide Section") { includesSources = false } }
                        }
                        if includesTags && (!store.sidebarCounts.tags.isEmpty || !store.tagFolders.groups.isEmpty) {
                            DisclosureGroup(isExpanded: $showTags) {
                                ForEach(tagRows, id: \.self) { tagRow($0) }
                            } label: {
                                Text("Tags").contextMenu {
                                    Toggle("Most used first", isOn: $frequentTags)
                                    Button("Manage Tag Folders") { managingTags = true }
                                    Button("Hide Section") { includesTags = false }
                                }
                            }.padding(.vertical, 4)
                        }
                        if includesCollections {
                        HStack {
                            Button {
                                showCollections.toggle()
                            } label: {
                                Label("Collections", systemImage: showCollections ? "chevron.down" : "chevron.right")
                            }.buttonStyle(.plain)
                            Spacer()
                            Menu {
                                Button("Manual Order", systemImage: alphabetical ? "list.bullet" : "checkmark") { alphabetical = false }
                                Button("Alphabetical", systemImage: alphabetical ? "checkmark" : "textformat.abc") { alphabetical = true }
                            } label: { Image(systemName: "arrow.up.arrow.down") }.fixedSize().accessibilityLabel("Sort collections")
                        }.padding(.vertical, 5)
                        .contextMenu { Button("Hide Section") { includesCollections = false } }
                        .modifier(CollectionFolderDrop(store: store))
                        let parents = Set(store.folders.compactMap { item in item.lastIndex(of: "/").map { String(item[..<$0]) } })
                        ForEach(visible, id: \.self) { path in row(path, branch: parents.contains(path)).id(path) }
                        Button("New Collection", systemImage: "folder.badge.plus") { edit("") }
                            .buttonStyle(.borderless).padding(.vertical, 10).frame(maxWidth: .infinity)
                            .dropDestination(for: CollectionDrag.self) { values, _ in accept(values, at: "") }
                        }
                    }
                }
                .focusable().focused($focused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], action: key)
                .onChange(of: selectedRow) { _, next in
                    if case let .folder(path) = next { reader.scrollTo(path) }
                    else { reader.scrollTo(next) }
                }
            }
        }
        .padding(10)
        .background(.thinMaterial)
        .frame(width: compact ? nil : min(380, max(208, width + resize)))
        .overlay(alignment: .trailing) {
            if !compact {
                Color.clear.frame(width: 8).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .updating($resize) { value, delta, _ in delta = value.translation.width }
                        .onEnded { value in width = min(380, max(208, width + value.translation.width)) })
                    .onTapGesture(count: 2) { width = 238 }
                    .accessibilityLabel("Resize sidebar")
            }
        }
        .trashRequest($trashDrop, store: store)
        .sheet(isPresented: $managingTags) { TagBrowser(store: store) }
        .sheet(item: $transfer) { branch in
            LibraryTransfer(store: store, pins: branch.pins, branch: branch)
        }
        .alert(renaming ? "Rename Collection" : "New Collection", isPresented: $editing) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button(LocalizedStringKey(renaming ? "Rename" : "Create")) {
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if renaming { change(.rename(title), [parent]) }
                else {
                    let path = parent.isEmpty ? title : parent + "/" + title
                    showCollections = true
                    collapsed.remove(parent)
                    Task { await store.saveCollections(store.folders + [path]) }
                }
            }.disabled(name.contains("/") || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Remove collections and their subcollections? Pins will stay in your library.", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove Collections", role: .destructive) { change(.remove, pending) }
        }
    }
}
