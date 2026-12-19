// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct ConnectedNote: Sendable {
    let file: URL
    let original: Data
    var text: String

    init(_ file: URL) throws {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard ["txt", "md", "markdown"].contains(file.pathExtension.lowercased()),
              info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? .max) < 4_000_000
        else { throw CocoaError(.fileReadNoPermission) }
        self.file = file
        original = try VaultFileAccess(coordinated: true).data(at: file)
        guard let decoded = String(data: original, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        text = decoded
    }

    func save() throws {
        var failure: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &failure) { target in
            result = Result {
                let attrs = try target.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
                guard attrs.isSymbolicLink == false, attrs.isRegularFile == true,
                      try Data(contentsOf: target) == original else {
                    throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "This note changed elsewhere. Copy your text and reopen it before saving."])
                }
                try Data(text.utf8).write(to: target, options: .atomic)
            }
        }
        if let failure { throw failure }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }
}

struct ConnectedNoteEditor: View {
    let file: URL
    @State private var note: ConnectedNote?
    @State private var text = ""
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack {
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                TextEditor(text: $text).font(.body.monospaced()).disabled(note == nil || saving)
                Text("Save changes the original file in this connected folder.").font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle(file.lastPathComponent)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard var revision = note else { return }
                        revision.text = text
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                try await Task.detached { [revision] in try revision.save() }.value
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }.disabled(note == nil || note?.text == text || saving)
                }
            }
        }
        .interactiveDismissDisabled(note?.text != text && note != nil)
        .task {
            do {
                let loaded = try await Task.detached { try ConnectedNote(file) }.value
                note = loaded
                text = loaded.text
            } catch { self.error = error.localizedDescription }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }
}
