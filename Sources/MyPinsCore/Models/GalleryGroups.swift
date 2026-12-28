// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension CollectionTree {
    static func children(of parent: String?, in paths: [String]) -> [String] {
        let prefix = parent.map { $0 + "/" } ?? ""
        return paths.filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
    }
}

extension ClipStore {
    var galleryChildCollections: [String] {
        guard selectedFilter == .all, folderSelection.count <= 1, searchQuery.isEmpty, stackPath.isEmpty else { return [] }
        return CollectionTree.children(of: selectedFolder, in: folders)
    }

    public var hasGalleryGroups: Bool { !stackChildren.isEmpty || !galleryChildCollections.isEmpty }

    public var canGoBackInLibrary: Bool { !stackPath.isEmpty || selectedFolder != nil }

    public func goBackInLibrary() {
        guard canGoBackInLibrary else { return }
        if !stackPath.isEmpty {
            showStack(Array(stackPath.dropLast()))
        } else {
            let parent = selectedFolder.flatMap { folder in folder.lastIndex(of: "/").map { String(folder[..<$0]) } }
            openGalleryCollection(parent)
        }
    }

    func openGalleryCollection(_ path: String?) {
        selecting = false
        searchQuery = ""
        selectedFilter = .all
        selectedFolder = path
        showStack([])
    }
}

struct GalleryGroups: View {
    @ObservedObject var store: ClipStore
    let size: CGFloat
    let spacing: CGFloat
    let importDrop: (([NSItemProvider], String) -> Bool)?

    private struct Card: Identifiable {
        let id: String
        let title: String
        let collection: Bool
        let count: Int
        let covers: [Clip]
        var key: String { (collection ? "folder:" : "stack:") + id }
    }

    private var cards: [Card] {
        let folders = store.galleryChildCollections
        let prefix = store.selectedFolder.map { $0 + "/" } ?? ""
        let children = Set(folders)
        var coversByFolder = [String:[Clip]]()
        var coversByStack = [String:[Clip]]()
        let stackDepth = store.stackPath.count
        for pin in store.clips {
            if let path = pin.stackPath, path.count > stackDepth {
                let stack = path[stackDepth]
                if coversByStack[stack, default: []].count < 4 { coversByStack[stack, default: []].append(pin) }
            }
            if !children.isEmpty {
                var visited = Set<String>()
                for path in pin.paths where path.hasPrefix(prefix) {
                    if let head = path.dropFirst(prefix.count).split(separator: "/").first {
                        let child = prefix + String(head)
                        if children.contains(child), visited.insert(child).inserted,
                           coversByFolder[child, default: []].count < 4 {
                            coversByFolder[child, default: []].append(pin)
                        }
                    }
                }
            }
        }
        return folders.map { path in
            Card(id: path, title: String(path.dropFirst(prefix.count)), collection: true,
                 count: store.sidebarCounts.paths[path, default: 0], covers: coversByFolder[path, default: []])
        } + store.stackChildren.map { group in
            Card(id: group.id, title: group.id, collection: false, count: group.ids.count, covers: coversByStack[group.id, default: []])
        }
    }

    @ViewBuilder
    private func collectionDrop(_ card: Card, @ViewBuilder content: () -> some View) -> some View {
        if card.collection {
            content().modifier(CollectionDropSurface(store: store, importFiles: importDrop.map { importer in
                { importer($0, card.id) }
            }, accept: { values in
                guard store.folders.contains(card.id) else { return false }
                if values.count == 1, case .pin(let id) = values[0],
                   let pin = store.clips.first(where: { $0.id == id }) {
                    Task { await store.moveClip(pin, toFolder: card.id) }
                    return true
                }
                guard let ids = CollectionDrag.combinedPinIDs(values) else { return false }
                return store.dropSelection(ids, into: card.id)
            }))
        } else {
            content()
        }
    }

    var body: some View {
        let width = max(104, size)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: max(140, width * 1.45)), spacing: spacing)],
                  alignment: .leading, spacing: spacing) {
            ForEach(cards, id: \.key) { item in
                collectionDrop(item) {
                    Button {
                        if item.collection { store.openGalleryCollection(item.id) }
                        else { store.showStack(store.stackPath + [item.id]) }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Group {
                                if item.covers.isEmpty {
                                    Image(systemName: item.collection ? "folder" : "square.stack").font(.title2)
                                } else {
                                    GeometryReader { geometry in
                                        let width = max(1, (geometry.size.width - 2) / 2)
                                        let height = max(1, (geometry.size.height - 2) / 2)
                                        VStack(spacing: 2) {
                                            ForEach(0..<2) { row in
                                                HStack(spacing: 2) {
                                                    ForEach(0..<2) { column in
                                                        let index = row * 2 + column
                                                        Group {
                                                            if item.covers.indices.contains(index) {
                                                                PinThumbnail(store: store, clip: item.covers[index])
                                                            } else { Color.secondary.opacity(0.10) }
                                                        }
                                                        .frame(width: width, height: height)
                                                        .clipped()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity).frame(height: width * 0.62)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8)).clipped()
                            HStack(spacing: 5) {
                                Image(systemName: item.collection ? "folder" : "square.stack")
                                Text(item.title).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(item.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .font(.caption)
                        }
                        .padding(5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(item.title))
                    .accessibilityValue(Text(item.count, format: .number))
                }
            }
        }
        .padding(10)
    }
}
