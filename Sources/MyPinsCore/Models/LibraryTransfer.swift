// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct LibraryTransfer: View {
    @ObservedObject var store: ClipStore
    let pins: [Clip]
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
                    if moving {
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
                        let count = try await store.transferPins(pins, to: folder, move: moving) { processed = $0 }
                        message = "\(count) transferred, \(pins.count-count) skipped. Open the destination library to check your pins."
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
        .frame(width: 470, height: 380)
        #endif
    }
}