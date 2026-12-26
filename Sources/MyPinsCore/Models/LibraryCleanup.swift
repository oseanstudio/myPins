// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension Clip {
    func matchesImportedFile(hash: String, filename: String, collections: Set<String>) -> Bool {
        guard !isArchived, LibraryInventory.identity(self) == "file:" + hash,
              media.first?.filename == filename else { return false }
        if collections.isEmpty { return paths.isEmpty }
        return paths.contains(where: collections.contains)
    }
}

struct LibraryInventory: Sendable {
    let largest: [Clip]
    let repeats: [[Clip]]
    var diskBytes = 0
    var sharedBytes = 0

    static func identity(_ pin: Clip) -> String? {
        guard pin.trashedAt == nil else { return nil }
        if [Clip.clipboardImageURL, Clip.clipboardFileURL].contains(pin.url),
           pin.media.count == 1, let hash = pin.media.first?.sha256, !hash.isEmpty { return "file:" + hash }
        guard !pin.url.hasPrefix("https://clipboard.local/"),
              let url = URL(string: pin.url), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return "url:" + pin.url
    }

    static func consolidation(_ group: [Clip]) throws -> LibraryEdit {
        let sorted = group.sorted { $0.savedAt == $1.savedAt ? $0.id.uuidString < $1.id.uuidString : $0.savedAt < $1.savedAt }
        guard sorted.count > 1, Set(sorted.map(\.id)).count == sorted.count,
              let first = sorted.first, let key = identity(first), key.hasPrefix("file:"),
              sorted.allSatisfy({ !$0.isArchived && identity($0) == key }) else { throw PinEdit.Conflict.changed }
        var keeper = first
        let date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        var edits = [PinEdit]()
        for copy in sorted.dropFirst() {
            for path in copy.paths where !keeper.paths.contains(path) {
                if keeper.folder == nil { keeper.folder = path }
                else { keeper.additionalFolders = (keeper.additionalFolders ?? []) + [path] }
            }
            for tag in copy.tags where !keeper.tags.contains(tag) { keeper.tags.append(tag) }
            for url in copy.sourceLinks ?? [] where keeper.sourceLinks?.contains(url) != true {
                keeper.sourceLinks = (keeper.sourceLinks ?? []) + [url]
            }
            keeper.isFavorite = keeper.isFavorite || copy.isFavorite
            var trashed = copy
            trashed.trashedAt = date
            edits.append(PinEdit(before: copy, after: trashed))
        }
        return LibraryEdit(title: "Merge Duplicates", pins: [PinEdit(before: first, after: keeper)] + edits,
                           requireUnchangedOnRedo: true)
    }

    init(_ pins: [Clip]) {
        let active = pins.filter { $0.trashedAt == nil }.sorted { $0.savedAt < $1.savedAt }
        largest = active.filter { !$0.media.isEmpty }.sorted { $0.bytes > $1.bytes }
        var seen = Set<String>()
        var groups: [String:[Clip]] = [:]
        for pin in active {
            for file in pin.media {
                if seen.insert(file.sha256).inserted { diskBytes += file.byteSize }
                else { sharedBytes += file.byteSize }
            }
            if let key = Self.identity(pin) { groups[key, default: []].append(pin) }
        }
        repeats = groups.values.filter { $0.count > 1 }.sorted { $0.count > $1.count }
    }
}

struct LibraryCleanup: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var inventory: LibraryInventory?
    @State private var pending: Clip?
    @State private var merging: [Clip]?
    @State private var status = ""
    @State private var busy = false
    @State private var duplicates = true
    @State private var refresh = UUID()
    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    var body: some View {
        NavigationStack {
            List {
                DuplicatePicker(key: "reuseLocalFiles", label: "Duplicate Files").defaultAppStorage(store.appearance)
                Text("When a file is already saved, add it to the chosen collection. New notes and custom author details always create a separate pin.")
                    .font(.caption).foregroundStyle(.secondary)
                if !status.isEmpty { Text(status) }
                if let inventory {
                    LabeledContent("Unique media", value: size(inventory.diskBytes))
                    LabeledContent("Saved by sharing identical files", value: size(inventory.sharedBytes))
                    Picker("Review", selection: $duplicates) {
                        Text("Repeated Pins").tag(true)
                        Text("Largest Pins").tag(false)
                    }.pickerStyle(.segmented)
                    if duplicates {
                        if inventory.repeats.isEmpty { Text("No repeated files or links found.") }
                        ForEach(inventory.repeats.indices, id: \.self) { index in
                            Section("Group \(index + 1) · \(inventory.repeats[index].count) pins") {
                                let group = inventory.repeats[index]
                                ForEach(group) { row($0) }
                                if (try? LibraryInventory.consolidation(group)) != nil {
                                    Button("Merge Duplicates") { merging = group }
                                }
                            }
                        }
                    } else {
                        ForEach(inventory.largest) { row($0) }
                    }
                } else if status.isEmpty { ProgressView() }
            }
            .navigationTitle("Clean Up Library")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .disabled(busy)
            .alert("Merge Duplicates", isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }), presenting: merging) { group in
                Button("Merge Duplicates", role: .destructive) {
                    busy = true
                    Task {
                        do { try await store.consolidateFiles(group); status = "" }
                        catch { status = error.localizedDescription }
                        refresh = UUID()
                        busy = false
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { group in
                Text(verbatim: ((try? LibraryInventory.consolidation(group).pins.first?.before.displayTitle) ?? "") + "\n" +
                     AppLanguage.text("Keep the oldest pin with all collections, tags, links and favorites. Other copies and their notes go to Trash."))
            }
            .alert("Move this pin to Trash?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { pin in
                Button("Move to Trash", role: .destructive) {
                    busy = true
                    Task {
                        await store.editClip(id: pin.id) { $0.trashedAt = Date() }
                        status = store.lastError ?? ""
                        refresh = UUID()
                        busy = false
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { pin in
                Text(pin.displayTitle + "\nThis removes the pin from all its collections. You can restore it from Trash. Other pins keep shared files.")
            }
            .task(id: refresh) {
                do {
                    guard let snapshot = try await store.basicClipsArchive() else { throw NoteIssue.unavailable }
                    let pins = snapshot.clips
                    let report = await Task.detached(priority: .utility) { LibraryInventory(pins) }.value
                    guard store.isUnlocked, !Task.isCancelled else { return }
                    inventory = report
                    if snapshot.downloadsPending { status = "Some iCloud records are still downloading." }
                } catch { status = error.localizedDescription }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 560)
        #endif
    }

    func row(_ pin: Clip) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(pin.displayTitle).lineLimit(2)
                if !pin.notes.isEmpty { Text(pin.notes).lineLimit(2).font(.caption) }
                Text(([pin.savedAt.formatted()] + pin.paths + pin.tags).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(size(pin.bytes)).font(.caption).monospacedDigit()
            Button("Trash", systemImage: "trash") { pending = pin }
                .buttonStyle(.borderless).labelStyle(.iconOnly)
        }
    }
}