// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

public enum NoteIssue: LocalizedError {
    case conflict, invalid, unavailable
    public var errorDescription: String? {
        switch self {
        case .conflict: "The original note changed or was removed. Reopen it before editing."
        case .invalid: "Add some text. Notes can contain up to 1 MB of text."
        case .unavailable: "The library is busy or locked. Please try again."
        }
    }
}

public struct LibraryNote: Codable, Sendable, Equatable {
    public let id: UUID?
    public var title: String
    public var body: String
    private let originalTitle: String?
    private let originalBody: String?

    public init(_ pin: Clip? = nil) {
        id = pin?.id
        title = pin?.title ?? ""
        body = pin?.postText ?? ""
        originalTitle = pin?.title
        originalBody = pin?.postText
    }

    var previousBody: String? { originalBody }
    var hasChanges: Bool { id == nil || originalBody != body || originalTitle != title }

    public func validate() throws {
        guard title.utf8.count <= 4096, body.utf8.count <= 1_048_576,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteIssue.invalid }
    }

    func apply(to pin: inout Clip) throws {
        try validate()
        guard pin.id == id, pin.url == Clip.clipboardTextURL, pin.trashedAt == nil,
              pin.title == originalTitle, pin.postText == originalBody else { throw NoteIssue.conflict }
        pin.title = title
        pin.postText = body
        pin.rawExtractedText = body
    }
}

struct NoteEditor: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var note: LibraryNote
    @State private var saving = false
    @State private var warning = ""
    @State private var confirm = false
    @FocusState private var focused: Bool
    let original: LibraryNote

    init(store: ClipStore, pin: Clip? = nil) {
        self.store = store
        original = LibraryNote(pin)
        _note = State(initialValue: LibraryNote(pin))
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                TextField("Title", text: $note.title).font(.title2.bold()).textFieldStyle(.plain)
                Divider()
                TextEditor(text: $note.body).font(.body).focused($focused)
                if !warning.isEmpty { Text(warning).foregroundStyle(.red) }
                Text("\(note.body.count) characters").font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle(LocalizedStringKey(note.id == nil ? "New Note" : "Edit Note"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if original == note { dismiss() } else { confirm = true } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        let draft = note
                        Task {
                            do { try await store.saveNote(draft); dismiss() }
                            catch { warning = error.localizedDescription }
                            saving = false
                        }
                    }.keyboardShortcut("s", modifiers: .command)
                    .disabled(note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isBusy)
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(original != note || saving)
        .confirmationDialog("Discard changes?", isPresented: $confirm) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .onAppear { focused = true }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 600, minHeight: 380, idealHeight: 520)
        #endif
    }
}

public struct LinkedText: View {
    let value: String
    public init(_ value: String) { self.value = value }
    public var body: some View { Text(Self.linked(value)).textSelection(.enabled) }

    static func linked(_ value: String) -> AttributedString {
        var result = AttributedString(value)
        guard value.utf8.count <= 1_048_576,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        for match in detector.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.user == nil, url.password == nil, let range = Range(match.range, in: value),
                  let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[start..<end].link = url
        }
        return result
    }
}