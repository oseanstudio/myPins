// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

enum BatchRename {
    static func title(_ input: String, index: Int, count: Int) throws -> String {
        let base = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = base + (count > 1 ? String(format: " %03d", index + 1) : "")
        guard !base.isEmpty, !base.hasPrefix("."), ArchivedMedia.validBase(result)
        else { throw CocoaError(.fileWriteInvalidFileName) }
        return result
    }

    static func filename(_ input: String, file: URL, index: Int, count: Int) throws -> String {
        let ext = file.pathExtension
        var name = try title(input, index: index, count: count)
        if !ext.isEmpty, !name.lowercased().hasSuffix("." + ext.lowercased()) { name += "." + ext }
        guard name.utf8.count <= 255 else { throw CocoaError(.fileWriteInvalidFileName) }
        return name
    }

    static func apply(_ input: String, to pin: inout Clip, index: Int, count: Int) throws {
        let name = try title(input, index: index, count: count)
        var media = pin.media
        for i in media.indices {
            let suffix = media.count > 1 ? String(format: " - %02d", i + 1) : ""
            guard media[i].rename(name + suffix) else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        pin.title = name
        pin.media = media
    }

    static func preview(_ input: String, pins: [Clip]) throws -> [String] {
        var names = [String]()
        for (i, original) in pins.enumerated() {
            var pin = original
            try apply(input, to: &pin, index: i, count: pins.count)
            if pin.media.isEmpty { names.append(pin.title) }
            else { names += pin.media.compactMap(\.filename) }
        }
        return names
    }
}

struct RenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let preview: (String) throws -> [String]
    let save: (String) async -> String?
    @State private var input = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        let names = (try? preview(input)) ?? []
        VStack(alignment: .leading, spacing: 14) {
            Text("Rename").font(.title2.bold())
            TextField("Name", text: $input).textFieldStyle(.roundedBorder).focused($focused)
                .disabled(saving).onChange(of: input) { _, _ in error = nil }
            if let error { Text(verbatim: error).foregroundStyle(.red) }
            else if !input.isEmpty && names.isEmpty {
                Text("Use a short name without path separators.").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(names.indices, id: \.self) { i in
                        Text(verbatim: names[i]).lineLimit(1).truncationMode(.middle)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    saving = true
                    Task {
                        error = await save(input)
                        saving = false
                        if error == nil { dismiss() }
                    }
                }.keyboardShortcut(.defaultAction).disabled(names.isEmpty)
            }.disabled(saving)
        }.padding(20).interactiveDismissDisabled(saving)
        .onAppear { focused = true }
        #if os(macOS)
        .frame(width: 400, height: 330)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

struct RenamePins: View {
    @ObservedObject var store: ClipStore
    let pins: [Clip]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RenameSheet { try BatchRename.preview($0, pins: pins) } save: { input in
            let originals = pins
            let ok = await store.batch(originals.map(\.id)) { index, pin in
                let previous = originals[index]
                guard previous.title == pin.title, previous.media == pin.media, pin.trashedAt == nil
                else { throw CocoaError(.fileWriteNoPermission) }
                try BatchRename.apply(input, to: &pin, index: index, count: originals.count)
            }
            return ok ? nil : store.lastError ?? "Could not rename the selection."
        }
        .onChange(of: store.isUnlocked) { _, unlocked in if !unlocked { dismiss() } }
    }
}

public extension View {
    func renamePinsSheet(_ selection: Binding<[Clip]>, store: ClipStore) -> some View {
        sheet(isPresented: Binding(get: { !selection.wrappedValue.isEmpty }, set: {
            if !$0 { selection.wrappedValue = [] }
        })) {
            RenamePins(store: store, pins: selection.wrappedValue)
        }
    }
}
