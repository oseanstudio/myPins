// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI

extension View {
    func pinFolderMenu(clip: Clip, store: ClipStore) -> some View {
        modifier(PinFolderMenu(clip: clip, store: store))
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
                    ForEach(store.folders, id: \.self) { folder in
                        Button(folder, systemImage: folder == clip.folder ? "checkmark" : "folder") {
                            move(to: folder)
                        }
                        .disabled(folder == clip.folder)
                    }
                    if !store.folders.isEmpty { Divider() }
                    Button("New Folder…", systemImage: "folder.badge.plus") {
                        newFolderName = ""
                        showsNewFolder = true
                    }
                    if clip.folder != nil {
                        Button("Remove from Folder") { move(to: nil) }
                    }
                }
            }
            .alert("New Folder", isPresented: $showsNewFolder) {
                TextField("Folder Name", text: $newFolderName)
                Button("Create & Move") { move(to: newFolderName) }
                    .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
    }

    private func move(to folder: String?) {
        Task { await store.moveClip(clip, toFolder: folder) }
    }
}
