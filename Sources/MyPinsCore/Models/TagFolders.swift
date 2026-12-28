// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct TagFolders: Codable, Equatable, Sendable {
    private(set) var groups = [String:Set<String>]()
    enum Change: Sendable {
        case create(String), move(String, String?), dissolve(String), rename(String, String)
    }

    mutating func apply(_ change: Change) throws {
        switch change {
        case .create(let name):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 256,
                  !groups.keys.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
                else { throw CollectionChange.Failure.collision }
            groups[name] = []
        case .rename(let old, let new):
            guard let members = groups[old] else { throw CollectionChange.Failure.invalid }
            try apply(.create(new))
            groups[new] = members
            groups.removeValue(forKey: old)
        case .move(let raw, let destination):
            let tag = raw.lowercased()
            guard !tag.isEmpty, destination == nil || groups.keys.contains(where: { $0 == destination })
                else { throw CollectionChange.Failure.invalid }
            for name in Array(groups.keys) { groups[name]?.remove(tag) }
            if let destination { groups[destination]?.insert(tag) }
        case .dissolve(let name): groups.removeValue(forKey: name)
        }
    }

    static func query(_ name: String, group: Bool) -> String {
        (group ? "taggroup:" : "tag:") + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name)
    }
}

struct TagCounts: Sendable {
    var pins = [String:Set<UUID>]()
    var labels = [String:String]()
    init(_ clips: [Clip] = []) {
        for clip in clips where clip.trashedAt == nil && !clip.isArchived {
            for tag in clip.tags {
                let key = tag.lowercased()
                labels[key] = tag
                pins[key, default: []].insert(clip.id)
            }
        }
    }
    func count(_ tags: Set<String>) -> Int {
        tags.reduce(into: Set<UUID>()) { $0.formUnion(pins[$1] ?? []) }.count
    }
}

public struct QuickTagActions: View {
    private let store: ClipStore
    private let clip: Clip

    public init(store: ClipStore, clip: Clip) {
        self.store = store
        self.clip = clip
    }

    public var body: some View {
        let applied = Set(clip.tags.map { $0.lowercased() })
        let tags = Self.choices(applied: clip.tags, frequent: store.sidebarCounts.quickTags)
        ForEach(tags, id: \.self) { name in
            let key = name.lowercased()
            Button(name, systemImage: applied.contains(key) ? "checkmark" : "tag") {
                Task {
                    await store.editClip(id: clip.id) { pin in
                        if pin.tags.contains(where: { $0.lowercased() == key }) {
                            pin.tags.removeAll { $0.lowercased() == key }
                        } else {
                            pin.tags.append(name)
                        }
                    }
                }
            }
        }
    }

    static func choices(applied: [String], frequent: [String]) -> [String] {
        var seen = Set<String>()
        return (applied + frequent).filter { seen.insert($0.lowercased()).inserted }
    }
}

struct TagBrowser: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var counts = TagCounts()
    @State private var creating = false
    @State private var old: String?
    @State private var title = ""
    @State private var query = ""
    @State private var error: String?
    @AppStorage("frequentTagsFirst") private var frequent = false

    private func update(_ change: TagFolders.Change) {
        Task {
            do { try await store.editTagFolders(change); error = nil }
            catch { self.error = error.localizedDescription }
        }
    }

    private func show(_ name: String, group: Bool) {
        store.selectedFilter = .all
        store.selectedFolder = nil
        store.showStack([])
        store.searchQuery = TagFolders.query(name, group: group)
        Task { try? await store.reloadSearchResults() }
        dismiss()
    }

    private func section(_ folder: String?, tags: Set<String>) -> some View {
        let rows = tags.filter { counts.labels[$0] != nil && (query.isEmpty || $0.localizedCaseInsensitiveContains(query)) }
            .sorted { a,b in
                let left = counts.pins[a]?.count ?? 0, right = counts.pins[b]?.count ?? 0
                return frequent && left != right ? left > right : a.localizedStandardCompare(b) == .orderedAscending
            }
        return Section {
            ForEach(rows, id: \.self) { tag in
                HStack {
                    Button { show(tag, group: false) } label: {
                        Label(counts.labels[tag] ?? tag, systemImage: "tag")
                    }.buttonStyle(.plain)
                    Spacer()
                    Text(String(counts.pins[tag]?.count ?? 0)).foregroundStyle(.secondary)
                    Menu {
                        if folder != nil { Button("Ungroup") { update(.move(tag,nil)) } }
                        ForEach(store.tagFolders.groups.keys.sorted(), id: \.self) { name in
                            if name != folder { Button(AppLanguage.text("Move to ") + name) { update(.move(tag,name)) } }
                        }
                    } label: { Image(systemName: "folder") }.fixedSize().accessibilityLabel("Move tag")
                }
                .draggable(tag)
            }
        } header: {
            HStack {
                if let folder {
                    Button(folder) { show(folder, group: true) }.buttonStyle(.plain)
                    Spacer()
                    Text(String(counts.count(tags)))
                    Menu {
                        Button("Rename") { old = folder; title = folder; creating = true }
                        Button("Dissolve Folder") { update(.dissolve(folder)) }
                    } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
                } else { Text("Ungrouped"); Spacer() }
            }.contentShape(Rectangle())
            .dropDestination(for: String.self) { values, _ in
                guard values.count == 1, let key = values.first, counts.labels[key] != nil else { return false }
                update(.move(key, folder))
                return true
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack {
                HStack {
                    Button("New Folder", systemImage: "folder.badge.plus") { old = nil; title = ""; creating = true }
                    Spacer()
                    Toggle("Most used first", isOn: $frequent).fixedSize()
                }.padding(.horizontal)
                if let error { Text(error).foregroundStyle(.red) }
                List {
                    let groups = store.tagFolders.groups
                    ForEach(groups.keys.sorted(), id: \.self) { name in section(name, tags: groups[name] ?? []) }
                    section(nil, tags: Set(counts.labels.keys).subtracting(groups.values.flatMap { $0 }))
                }.searchable(text: $query, prompt: "Filter tags")
            }
            .navigationTitle("Tags")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
        .task { counts = await store.tagCounts() }
        .alert(old == nil ? "New Tag Folder" : "Rename Tag Folder", isPresented: $creating) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                update(old.map { .rename($0,name) } ?? .create(name))
            }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}