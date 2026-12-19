// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// An explicit exchange document, never a path to the vault.
public struct NoteWorkspace: Codable, Sendable {
    public struct Entry: Codable, Identifiable, Sendable {
        public let id: UUID
        public var draft: LibraryNote
        fileprivate var history: [Revision]? = nil
    }
    fileprivate struct Revision: Codable, Sendable {
        let title: String
        let body: String
    }
    private let format: String
    public private(set) var entries: [Entry]

    public init(_ pins: [Clip]) {
        format = "org.mypins.notes.v1"
        entries = pins.compactMap { pin in
            guard pin.trashedAt == nil, pin.url == Clip.clipboardTextURL else { return nil }
            return Entry(id: pin.id, draft: LibraryNote(pin))
        }
    }

    public static func load(_ file: URL) throws -> Self {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= 32 * 1024 * 1024 else { throw NoteIssue.invalid }
        let data = try Data(contentsOf: file)
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.format == "org.mypins.notes.v1",
              Set(result.entries.map(\.id)).count == result.entries.count,
              result.entries.allSatisfy({ $0.draft.id == nil || $0.draft.id == $0.id }) else { throw NoteIssue.invalid }
        return result
    }

    public func save(_ file: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= 32 * 1024 * 1024 else { throw NoteIssue.invalid }
        try data.write(to: file, options: .atomic)
    }

    public mutating func write(id: UUID?, title: String, body: String) throws -> UUID {
        let target = id ?? UUID()
        let index = entries.firstIndex { $0.id == target }
        guard id == nil || index != nil else { throw NoteIssue.conflict }
        var draft = index.map { entries[$0].draft } ?? LibraryNote()
        draft.title = title
        draft.body = body
        try draft.validate()
        if let index {
            let previous = entries[index].draft
            guard previous != draft else { return target }
            var history = Array((entries[index].history ?? []).suffix(9))
            history.append(Revision(title: previous.title, body: previous.body))
            entries[index].history = history
            entries[index].draft = draft
        }
        else { entries.append(Entry(id: target, draft: draft)) }
        return target
    }

    public mutating func replace(id: UUID, find: String, replacement: String) throws {
        guard !find.isEmpty, let draft = entries.first(where: { $0.id == id })?.draft,
              let match = draft.body.range(of: find, options: .literal),
              draft.body.range(of: find, options: [.literal, .backwards]) == match else { throw NoteIssue.conflict }
        let body = draft.body.replacingCharacters(in: match, with: replacement)
        _ = try write(id: id, title: draft.title, body: body)
    }

    public mutating func undo(id: UUID) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              let previous = entries[index].history?.last else { throw NoteIssue.conflict }
        var draft = entries[index].draft
        draft.title = previous.title
        draft.body = previous.body
        try draft.validate()
        entries[index].draft = draft
        entries[index].history?.removeLast()
    }
}

struct NoteReview: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var drafts: [NoteWorkspace.Entry] = []
    @State private var status = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            VStack {
                Button("Open Notes File", systemImage: "doc") { choosing = true }
                if !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary) }
                List(drafts) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.draft.title.isEmpty ? "Untitled" : item.draft.title).font(.headline)
                        if let original = item.draft.previousBody {
                            DisclosureGroup("Previous text") { Text(original).textSelection(.enabled) }
                        }
                        Text(item.draft.body).textSelection(.enabled)
                        Button(LocalizedStringKey(item.draft.id == nil ? "Save New Note" : "Apply Edit")) {
                            saving = true
                            Task {
                                defer { saving = false }
                                do {
                                    try await store.saveNote(item.draft, newID: item.id)
                                    drafts.removeAll { $0.id == item.id }
                                    status = "Saved to myPins"
                                } catch { status = error.localizedDescription }
                            }
                        }.buttonStyle(.bordered)
                    }.padding(.vertical, 6)
                }
            }
            .padding()
            .navigationTitle("Review Note Changes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
            do {
                let file = try result.get()
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                drafts = try NoteWorkspace.load(file).entries.filter { $0.draft.hasChanges }
                status = drafts.isEmpty ? "No changes to review." : "Only the edits you approve will be saved."
            } catch { status = "Choose a valid myPins notes export." }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }
}