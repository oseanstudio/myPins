// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI

extension View {
    func pinFolderMenu(clip: Clip, store: ClipStore) -> some View {
        modifier(PinFolderMenu(clip: clip, store: store))
    }
}

struct FolderButton: View {
    let folders: [String]
    let current: String?
    var compact = false
    let choose: (String?) -> Void
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        Menu {
            FolderChoices(folders: folders, current: current, choose: choose, create: {
                name = ""
                creating = true
            })
        } label: {
            Label(current ?? "Folder", systemImage: current == nil ? "folder.badge.plus" : "folder.fill")
                .lineLimit(1)
                .labelStyle(FolderLabelStyle(compact: compact))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(current.map { "Change folder from \($0)" } ?? "Choose or create a folder")
        .newFolderAlert(visible: $creating, name: $name, choose: choose)
    }
}

private struct FolderLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if !compact { configuration.title.frame(maxWidth: 110, alignment: .leading) }
        }
    }
}

private struct FolderChoices: View {
    let folders: [String]
    let current: String?
    let choose: (String?) -> Void
    let create: () -> Void

    var body: some View {
        Button("New Folder…", systemImage: "folder.badge.plus", action: create)
        if current != nil { Button("Remove from Folder") { choose(nil) } }
        if !folders.isEmpty { Divider() }
        ForEach(folders, id: \.self) { folder in
            Button(folder, systemImage: folder == current ? "checkmark" : "folder") { choose(folder) }
                .disabled(folder == current)
        }
    }
}

private extension View {
    func newFolderAlert(visible: Binding<Bool>, name: Binding<String>, choose: @escaping (String?) -> Void) -> some View {
        alert("New Folder", isPresented: visible) {
            TextField("Folder Name", text: name)
            Button("Create") { choose(name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .disabled(name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct PinFolderMenu: ViewModifier {
    let clip: Clip
    @ObservedObject var store: ClipStore
    @State private var newFolderName = ""
    @State private var showsNewFolder = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Menu("Move to Folder", systemImage: "folder") {
                    FolderChoices(folders: store.folders, current: clip.folder, choose: move) {
                        newFolderName = ""
                        showsNewFolder = true
                    }
                }
            }
            .newFolderAlert(visible: $showsNewFolder, name: $newFolderName, choose: move)
    }

    private func move(to folder: String?) {
        Task { await store.moveClip(clip, toFolder: folder) }
    }
}
