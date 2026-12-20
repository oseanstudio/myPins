// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import ImageIO

struct SelectionSummary {
    var bytes = 0
    var files = 0
    var tags: [String]
    var collections: [String]
    var suggestions: [String]

    init(_ pins: [Clip]) {
        var sharedTags = Set(pins.first?.tags ?? [])
        var sharedFolders = Set(pins.first?.paths ?? [])
        var labels = [String: Int]()
        for pin in pins {
            bytes += pin.bytes
            files += pin.media.count
            sharedTags.formIntersection(pin.tags)
            sharedFolders.formIntersection(pin.paths)
            for word in pin.visual?.labels ?? [] { labels[word, default: 0] += 1 }
        }
        tags = sharedTags.sorted()
        collections = sharedFolders.sorted()
        suggestions = labels.keys.filter { !sharedTags.contains($0) }.sorted {
            let a = labels[$0] ?? 0, b = labels[$1] ?? 0
            return a == b ? $0 < $1 : a > b
        }.prefix(10).map { $0 }
    }
}

struct CameraField: Identifiable, Sendable {
    let id: String
    let value: String

    static func read(_ data: Data) -> [Self] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return [] }
        let exif = info[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = info[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        var result = [Self]()
        func add(_ title: String, _ value: String?) {
            if let value, !value.isEmpty { result.append(Self(id: title, value: value)) }
        }
        if let width = info["PixelWidth"] as? Int, let height = info["PixelHeight"] as? Int {
            let rotated = (info["Orientation"] as? Int ?? 1) >= 5
            add("Pixels", rotated ? "\(height) × \(width)" : "\(width) × \(height)")
        }
        add("Camera", tiff["Model"] as? String)
        add("Lens", exif["LensModel"] as? String)
        if let mm = exif["FocalLength"] as? NSNumber { add("Focal length", mm.stringValue + " mm") }
        if let iso = (exif["ISOSpeedRatings"] as? [NSNumber])?.first { add("ISO", iso.stringValue) }
        if let f = exif["FNumber"] as? NSNumber { add("Aperture", "ƒ/" + f.stringValue) }
        if let s = exif["ExposureTime"] as? Double, s > 0 {
            add("Shutter", s < 1 ? "1/" + String(format: "%.0f", 1 / s) + " s" : "\(s) s")
        }
        if let bias = exif["ExposureBiasValue"] as? NSNumber { add("Compensation", bias.stringValue + " EV") }
        add("Captured", exif["DateTimeOriginal"] as? String)
        return result
    }
}

struct SelectionInfo: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var renameSelection = [Clip]()
    @State private var fields: [CameraField] = []
    @State private var working = false
    @State private var failure = ""
    @State private var pendingTags = [String]()
    @State private var confirming = false
    private var selected: [Clip] {
        store.selection.isEmpty ? store.clips : store.clips.filter { store.selection.contains($0.id) }
    }

    var body: some View {
        let pins = selected
        let summary = SelectionSummary(pins)
        let single = pins.count == 1 ? pins.first : nil
        let canEdit = store.selectedFilter != .trash && (!store.selection.isEmpty || single != nil)
        NavigationStack {
            Form {
                if let single {
                    Section {
                        PinThumbnail(store: store, clip: single).frame(maxWidth: .infinity).frame(height: 160)
                        Text(single.displayTitle).font(.headline).textSelection(.enabled)
                            .onTapGesture(count: 2) { if canEdit { renameSelection = [single] } }
                        if let author = single.uploaderDisplayName ?? single.uploaderHandle { LabeledContent("Author", value: author) }
                        LabeledContent("Saved", value: single.savedAt.formatted())
                        if let seconds = single.playbackDuration { LabeledContent("Duration", value: String(format: "%.1f s", seconds)) }
                        ForEach(fields) { field in LabeledContent(field.id, value: field.value) }
                    }
                }
                Section(store.selection.isEmpty ? "Current view" : "Selection") {
                    LabeledContent("Pins", value: String(pins.count))
                    LabeledContent("Files", value: String(summary.files))
                    LabeledContent("Combined size", value: ByteCountFormatter.string(fromByteCount: Int64(summary.bytes), countStyle: .file))
                    LabeledContent("Shared tags", value: summary.tags.isEmpty ? "None" : summary.tags.joined(separator: ", "))
                    LabeledContent("Collections", value: summary.collections.isEmpty ? "None" : summary.collections.joined(separator: ", "))
                    if !pins.isEmpty && (single != nil || !store.selection.isEmpty) {
                        Menu("Copy", systemImage: "doc.on.doc") {
                            let names = pins.flatMap(\.media).compactMap(\.filename)
                            if !names.isEmpty { Button("Filenames") { copy(names) } }
                            Button("Item Links") { copy(pins.map { "mypins://item/" + $0.id.uuidString }) }
                            Button("References for Agent") { copy([Clip.agentReferences(pins)]) }
                        }
                    }
                    SnapshotButton(store: store, pins: pins)
                    if canEdit {
                        HStack {
                            Button("Copy Tags") { copy([summary.tags.joined(separator: ", ")]) }
                                .keyboardShortcut("c", modifiers: [.command,.shift])
                                .disabled(summary.tags.isEmpty)
                            Button("Paste Tags") {
                                #if os(macOS)
                                let text = NSPasteboard.general.string(forType: .string)
                                #else
                                let text = UIPasteboard.general.string
                                #endif
                                let parsed = (text ?? "").split { $0 == "," || $0.isNewline }
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                                guard !parsed.isEmpty, parsed.count <= 100, parsed.allSatisfy({ $0.count <= 100 }) else {
                                    failure = "Copy up to 100 short tags, separated by commas."
                                    return
                                }
                                pendingTags = parsed
                                confirming = true
                            }
                            .keyboardShortcut("v", modifiers: [.command,.shift])
                        }
                        Button("Rename", systemImage: "text.cursor") { renameSelection = pins }
                        Button("Edit Details", systemImage: "pencil") { editing = true }
                        Menu("Move to Collection", systemImage: "folder") {
                            Button("Inbox") { move(pins, nil) }
                            ForEach(store.folders, id: \.self) { name in Button(name) { move(pins, name) } }
                        }
                    }
                }
                if canEdit && !summary.suggestions.isEmpty {
                    Section("Suggested Tags") {
                        ForEach(summary.suggestions, id: \.self) { tag in
                            Button(tag, systemImage: "plus.circle") {
                                update(pins) { pin in
                                    if !pin.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                                        pin.tags.append(tag)
                                    }
                                }
                            }
                        }
                    }
                }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle("Info")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .disabled(working)
        .alert("Add tags to \(pins.count) pins?", isPresented: $confirming) {
            Button("Add Tags") {
                let tags = pendingTags
                update(pins) { pin in
                    for tag in tags where !pin.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                        pin.tags.append(tag)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(pendingTags.joined(separator: ", ")) }
        .renamePinsSheet($renameSelection, store: store)
        .sheet(isPresented: $editing, onDismiss: { if !store.selecting { dismiss() } }) { PinEditor(store: store, pins: pins) }
        .task(id: single?.id) {
            fields = []
            guard let image = single?.media.first(where: { $0.kind == .image }),
                  let data = try? await store.loadDecryptedMediaBytes(for: image) else { return }
            let metadata = await Task.detached(priority: .utility) { CameraField.read(data) }.value
            if !Task.isCancelled && store.isUnlocked { fields = metadata }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 510)
        #endif
    }

    private func copy(_ lines: [String]) {
        let text = lines.joined(separator: "\n")
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    private func move(_ pins: [Clip], _ target: String?) {
        update(pins) { pin in pin.folder = target; pin.additionalFolders = nil }
    }

    private func update(_ pins: [Clip], _ edit: @escaping @Sendable (inout Clip) -> Void) {
        working = true
        Task {
            if await store.batch(pins.map(\.id), edit: { _, pin in edit(&pin) }) { dismiss() }
            else { failure = store.lastError ?? "Could not update pins." }
            working = false
        }
    }
}