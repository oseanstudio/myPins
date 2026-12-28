// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

public enum CollectionDrag: Codable, Transferable {
    case pin(UUID)
    case pins(Set<UUID>)
    case collection(String)
    case folders(Set<String>)
    static func combinedPinIDs(_ values: [Self]) -> Set<UUID>? {
        var ids = Set<UUID>()
        for value in values {
            switch value {
            case .pin(let id): ids.insert(id)
            case .pins(let pins): ids.formUnion(pins)
            default: return nil
            }
        }
        return ids.isEmpty ? nil : ids
    }

    public static let contentType = UTType(exportedAs: "org.mypins.collection-item")
    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType).visibility(.ownProcess)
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
    private let options: (() -> Void)?
    private let sync: (() -> Void)?
    private let importDrop: (([NSItemProvider], String) -> Bool)?
    public init(store: ClipStore, sync: (() -> Void)? = nil, options: (() -> Void)? = nil,
                importDrop: (([NSItemProvider], String) -> Bool)? = nil, openPin: @escaping (Clip) -> Void) {
        self.options = options
        self.sync = sync
        self.importDrop = importDrop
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

    @ViewBuilder
    private func chip(_ title: String, folder: String?, inbox: Bool = false) -> some View {
        let chosen = store.selectedFolder == folder && (inbox ? store.selectedFilter == .inbox : store.selectedFilter == .all)
        let button = Button { select(folder, inbox: inbox) } label: {
            Label(title, systemImage: inbox ? "tray" : folder == nil ? "square.grid.2x2" : "folder")
                .font(.callout).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 6)
                .background(chosen ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08), in: Capsule())
        }.buttonStyle(.plain)
        if folder != nil || inbox {
            button.modifier(CollectionDropSurface(store: store, importFiles: folder.flatMap { folder in
                importDrop.map { importer in { importer($0, folder) } }
            }, accept: { acceptChipDrop($0, into: folder) }))
        } else {
            button
        }
    }

    private func acceptChipDrop(_ values: [CollectionDrag], into folder: String?) -> Bool {
        guard let value = values.first else { return false }
        if let folder, !store.folders.contains(folder) { return false }
        if let folder, values.count == 1, case let .collection(source) = value,
           let order = CollectionTree.moving(source, onto: folder, in: store.folders) {
            Task { await store.saveCollections(order) }
            return true
        }
        if values.count == 1, case let .pin(id) = value,
           let clip = store.clips.first(where: { $0.id == id }) {
            Task { await store.moveClip(clip, toFolder: folder) }
            return true
        }
        guard let ids = CollectionDrag.combinedPinIDs(values) else { return false }
        return store.dropSelection(ids, into: folder)
    }

    public var body: some View {
        HStack(spacing: 6) {
            if store.selecting {
                BatchBar(store: store)
            } else if let sync {
                Button { store.showsSidebar.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: store.selectedFolder ?? store.selectedFilter.localizedTitle)
                            .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("Collections")
                Spacer(minLength: 0)
                LibraryTools(store: store, openPin: openPin, options: options, sync: sync,
                             inspect: { inspecting = true }, createFolder: { create(nil) })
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
            if sync == nil && !store.selecting {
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

extension ClipStore {
    func removableCollectionMemberships(for ids: [UUID]) -> Set<String> {
        guard !folderSelection.isEmpty, selectedFilter == .all else { return [] }
        let targets = Set(ids)
        let pins = clips.filter { targets.contains($0.id) && $0.trashedAt == nil }
        guard !pins.isEmpty, pins.count == targets.count, pins.allSatisfy({ pin in
            pin.paths.contains { path in folderSelection.contains { path == $0 || path.hasPrefix($0 + "/") } }
        }) else { return [] }
        return folderSelection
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

struct CollectionDropSurface: ViewModifier {
    let store: ClipStore
    let importFiles: (([NSItemProvider]) -> Bool)?
    let accept: ([CollectionDrag]) -> Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        dropTarget(content)
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder private func dropTarget(_ content: Content) -> some View {
        if let importFiles {
            content.onDrop(of: [CollectionDrag.contentType, .folder, .image, .fileURL, .url, .text, .data],
                           isTargeted: $targeted) { providers in
                let internalProviders = providers.filter {
                    $0.hasItemConformingToTypeIdentifier(CollectionDrag.contentType.identifier)
                }
                guard !internalProviders.isEmpty else { return importFiles(providers) }
                guard store.isUnlocked, let root = store.vaultStatus?.vaultURL else { return false }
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
                    if values.count == count, store.isUnlocked, store.vaultStatus?.vaultURL == root {
                        _ = accept(values)
                    }
                }
                return true
            }
        } else {
            content.dropDestination(for: CollectionDrag.self) { values, _ in accept(values) }
                isTargeted: { targeted = $0 }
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

#if os(iOS)
public extension View {
    func mobileCollectionActions(_ clip: Clip, store: ClipStore) -> some View {
        modifier(MobilePinActions(store: store, clip: clip))
    }
}

import Photos

public struct MobileMove: View {
    @ObservedObject var store: ClipStore
    let clip: Clip
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    public init(store: ClipStore, clip: Clip) { self.store = store; self.clip = clip }
    private func move(_ folder: String?) {
        Task { await store.moveClip(clip, toFolder: folder); dismiss() }
    }
    public var body: some View {
        NavigationStack {
            List {
                Button("Inbox", systemImage: "tray") { move(nil) }
                ForEach(store.folders.filter { query.isEmpty || $0.localizedStandardContains(query) }, id: \.self) { folder in
                    Button { move(folder) } label: {
                        Label(folder, systemImage: folder == clip.folder ? "checkmark" : "folder")
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("Move to Collection").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }.presentationDetents([.medium, .large])
    }
}

public struct PhotoExport: View {
    let store: ClipStore
    let clip: Clip
    @State private var exporting = false
    public init(store: ClipStore, clip: Clip) { self.store = store; self.clip = clip }
    public static func media(in clip: Clip) -> ArchivedMedia? {
        let files = PinDownload.originals(clip.media)
        return files.first { $0.kind == .video } ?? files.first { $0.kind == .image }
    }
    static func title(_ item: ArchivedMedia) -> LocalizedStringKey {
        item.kind == .video ? "Save Video" : "Save Image"
    }
    public var body: some View {
        if let item = Self.media(in: clip) {
            Button(Self.title(item), systemImage: "square.and.arrow.down") { exporting = true }
                .disabled(exporting)
                .modifier(PhotoWriter(store: store, clip: clip, exporting: $exporting))
        }
    }
}

private struct PhotoWriter: ViewModifier {
    let store: ClipStore
    let clip: Clip
    @Binding var exporting: Bool
    @State private var result: String?
    @State private var share = false
    func body(content: Content) -> some View {
        content.onChange(of: exporting) { _, active in
            guard active, let item = PhotoExport.media(in: clip) else { return }
            Task {
                defer { exporting = false }
                guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil else {
                    share = true
                    return
                }
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else { share = true; return }
                guard let url = await store.decryptedMediaTempURL(for: item) else {
                    result = AppLanguage.text("Media unavailable")
                    return
                }
                let video = item.kind == .video
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: url, options: nil)
                    }
                    result = AppLanguage.text("Saved to Photos")
                } catch { result = error.localizedDescription }
            }
        }
        .sheet(isPresented: $share) { ShareOriginals(store: store, pins: [clip]) }
        .alert(result ?? "", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("OK") { result = nil }
        }
    }
}

private struct MobilePinActions: ViewModifier {
    @State private var trash = [UUID]()
    @State private var exporting = false
    @State private var moving = false
    @State private var details = false
    @State private var editing = false
    @ObservedObject var store: ClipStore
    let clip: Clip
    @State private var transfer: [Clip]?
    @State private var captureWebsite = false
    @State private var sharingPin = false
    @State private var renameSelection = [Clip]()

    func body(content: Content) -> some View {
        content.contextMenu {
            Button(LocalizedStringKey(clip.isFavorite ? "Remove Favorite" : "Favorite"), systemImage: "heart") {
                Task { await store.toggleFavorite(clip) }
            }
            Button("Move to Collection", systemImage: "folder") { moving = true }
            if let media = PhotoExport.media(in: clip) {
                Button(PhotoExport.title(media), systemImage: "square.and.arrow.down") { exporting = true }
            }
            Button("Share", systemImage: "square.and.arrow.up") { sharingPin = true }
            Button("Details & Tools", systemImage: "info.circle") { details = true }
            if clip.trashedAt == nil {
                Button("Move to Trash", systemImage: "trash", role: .destructive) { trash = [clip.id] }
            } else {
                Button("Restore", systemImage: "arrow.uturn.backward") {
                    Task { await store.editClip(id: clip.id) { $0.trashedAt = nil } }
                }
            }
        }
        .modifier(PhotoWriter(store: store, clip: clip, exporting: $exporting))
        .trashRequest($trash, store: store)
        .sheet(isPresented: $moving) { MobileMove(store: store, clip: clip) }
        .sheet(isPresented: $details) {
            NavigationStack {
              List {
                Button("Edit Pin", systemImage: "pencil") { editing = true }
                Button("Copy Item Link", systemImage: "link") {
                    UIPasteboard.general.string = "mypins://item/" + clip.id.uuidString
                    details = false
                }
                if let name = clip.media.first?.filename {
                    Button("Copy Filename", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = name
                        details = false
                    }
                }
                RotationActions(store: store, pins: store.transferSelection(for: clip))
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
                    Button("Edit Tags…", systemImage: "pencil") { editing = true }
                    QuickTagActions(store: store, clip: clip)
                }
                ShareLink(item: clip.reference) { Label("Share Reference", systemImage: "square.and.arrow.up") }
                if clip.visual != nil {
                    Button("Show Similar Images First", systemImage: "photo.stack") { store.rankSimilar(to: clip) }
                }
                if !clip.paths.isEmpty, !clip.isArchived, clip.trashedAt == nil {
                    Button("Show in Collection", systemImage: "folder") {
                        details = false
                        Task { await store.showInCollection(clip) }
                    }
                }
                if !store.folders.isEmpty && clip.trashedAt == nil { MembershipMenu(store: store, clip: clip) }
            }
              .navigationTitle("Details & Tools").navigationBarTitleDisplayMode(.inline)
              .toolbar { Button("Done") { details = false } }
              .sheet(isPresented: $editing) { PinEditor(store: store, pins: [clip]) }
              .pinTransferSheet($transfer, store: store)
              .renamePinsSheet($renameSelection, store: store)
              .snapshotConfirmation($captureWebsite, clip: clip, store: store)
            }
        }
        .sheet(isPresented: $sharingPin) { ShareOriginals(store: store, pins: [clip]) }
    }
}
#endif
