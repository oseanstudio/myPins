// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

public extension View {
    func pinTransferSheet(_ pins: Binding<[Clip]?>, store: ClipStore) -> some View {
        sheet(isPresented: Binding(get: { pins.wrappedValue != nil }, set: { if !$0 { pins.wrappedValue = nil } })) {
            if let snapshot = pins.wrappedValue { LibraryTransfer(store: store, pins: snapshot) }
        }
    }
}

public extension ClipStore {
    func transferSelection(for clip: Clip) -> [Clip] {
        guard selection.contains(clip.id), selecting else { return [clip] }
        return clips.filter { selection.contains($0.id) && $0.trashedAt == nil }
    }
}

struct LibraryTransfer: View {
    @ObservedObject var store: ClipStore
    let pins: [Clip]
    var branch: EncryptedVault.BranchTransfer? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var moving = false
    @State private var picking = false
    @State private var processed = 0
    @State private var message = ""
    @State private var active: Task<Void,Never>?
    @State private var finished = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Action", selection: $moving) {
                        Text("Copy").tag(false)
                        Text("Move").tag(true)
                    }.pickerStyle(.segmented)
                    Text("Choose an existing myPins library you’ve opened on this device. Pins keep their tags, collection names and original files. Canvas positions and drawings stay here.")
                    if let branch {
                        Text("\(branch.paths.count) collections including subcollections. Same-name folders merge. Archived pins are included. Trash and memberships outside this selection stay here.")
                        if moving {
                            Text("Pins used elsewhere stay in this library. Other originals move to Trash only after the copy is verified. Existing IDs and unfinished pins are skipped.")
                        }
                    } else if moving {
                        Text("After each copy is verified, its original moves to Trash. Existing IDs, missing files and unfinished pins are skipped.")
                    }
                    Button("Choose Destination Library…") { picking = true }
                }.disabled(active != nil || finished)
                if let active {
                    ProgressView(value: Double(processed), total: Double(max(pins.count, 1)))
                    Button("Stop") { active.cancel() }
                }
                if !message.isEmpty { Text(message) }
            }
            .formStyle(.grouped)
            .navigationTitle("Transfer \(pins.count) Pins")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if finished { store.selecting = false }
                        dismiss()
                    }.disabled(active != nil)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                guard case let .success(folder) = result else { return }
                message = ""
                active = Task {
                    defer { active = nil }
                    do {
                        let result = try await store.transferPins(pins, to: folder, move: moving, branch: branch) { processed = $0 }
                        message = "\(result.count) pins transferred, \(pins.count-result.count) skipped."
                        if let branch {
                            message += " \(branch.paths.count) collections added or merged."
                            if result.retained { message += " The source folders were kept because some items remain or the transfer stopped." }
                        }
                        finished = true
                    } catch {
                        message = "Couldn’t transfer pins. Check that the destination library is accessible and unlocked on this device."
                    }
                }
            }
        }
        .interactiveDismissDisabled(active != nil)
        .onDisappear { active?.cancel() }
        #if os(macOS)
        .frame(width: 470, height: branch == nil ? 380 : 500)
        #endif
    }
}