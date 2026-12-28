// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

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
            Label(current ?? AppLanguage.text("Folder"), systemImage: current == nil ? "folder.badge.plus" : "folder.fill")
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
    @State private var trash = [UUID]()
    let clip: Clip
    @ObservedObject var store: ClipStore
    @State private var newFolderName = ""
    @State private var showsNewFolder = false
    @State private var editing = false
    @State private var sharingPin = false
    @State private var renameSelection = [Clip]()
    @State private var transfer: [Clip]?
    @State private var captureWebsite = false
    @State private var openAttachmentError: String?
    @State private var desktopPictureError: String?

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func toggle(_ name: String) {
        Task {
            await store.editClip(id: clip.id) { pin in
                if let index = pin.tags.firstIndex(of: name) { pin.tags.remove(at: index) }
                else { pin.tags.append(name) }
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .alert("Could Not Open File", isPresented: Binding(
                get: { openAttachmentError != nil },
                set: { if !$0 { openAttachmentError = nil } }
            )) {
                Button("Done", role: .cancel) { openAttachmentError = nil }
            } message: {
                Text(verbatim: openAttachmentError ?? "")
            }
            .alert("Could Not Set Desktop Picture", isPresented: Binding(
                get: { desktopPictureError != nil },
                set: { if !$0 { desktopPictureError = nil } }
            )) {
                Button("Done", role: .cancel) { desktopPictureError = nil }
            } message: {
                Text(verbatim: desktopPictureError ?? "")
            }
            .contextMenu {
                DownloadButton(store: store, media: clip.media)
                if let url = BasicClipsShortcut.webURL(for: clip) {
                    Button("Copy Link", systemImage: "link") { copy(url.absoluteString) }
                    Link("Open Original", destination: url)
                }
                Menu("Move to Folder", systemImage: "folder") {
                    FolderChoices(folders: store.folders, current: clip.folder, choose: move) {
                        newFolderName = ""
                        showsNewFolder = true
                    }
                }
                Menu("More…", systemImage: "ellipsis.circle") {
                    if let url = BasicClipsShortcut.webURL(for: clip) {
                        ShareLink(item: url) { Text("Share Link") }
                    }
                    OpenAttachment(store: store, media: clip.media.first) { openAttachmentError = $0 }
                    DesktopWallpaper(store: store, media: clip.media.first { $0.kind == .image }) { desktopPictureError = $0 }
                    RotationActions(store: store, pins: store.transferSelection(for: clip))
                    LinkCardMenu(clip: clip, store: store, capture: $captureWebsite)
                    if !clip.media.isEmpty {
                        Button("Refresh Thumbnail", systemImage: "arrow.clockwise") { store.refreshThumbnail(clip) }
                    }
                    Button("Edit Pin…", systemImage: "pencil") { editing = true }
                    if (clip.folder != nil || !(clip.additionalFolders ?? []).isEmpty),
                       !clip.isArchived, clip.trashedAt == nil {
                        Button("Show in Collection", systemImage: "folder") { Task { await store.showInCollection(clip) } }
                    }
                    if clip.trashedAt == nil {
                        Button("Rename", systemImage: "text.cursor") { renameSelection = store.transferSelection(for: clip) }
                        Button("Transfer to Library…", systemImage: "folder.badge.arrow.forward") {
                            transfer = store.transferSelection(for: clip)
                        }.disabled(store.isBusy)
                    }
                    if clip.visual != nil {
                        Button("Show Similar Images First", systemImage: "photo.stack") { store.rankSimilar(to: clip) }
                    }
                    Button(LocalizedStringKey(clip.isFavorite ? "Remove Favorite" : "Favorite"), systemImage: "heart") {
                        Task { await store.toggleFavorite(clip) }
                    }
                    Menu("Tags", systemImage: "tag") {
                        Button("Edit Tags…") { editing = true }
                        Button("Copy Tags") { copy(clip.tags.joined(separator: ", ")) }.disabled(clip.tags.isEmpty)
                        Button("Paste Tags") {
                            guard let input = NSPasteboard.general.string(forType: .string), input.count <= 4096 else { return }
                            let tags = input.components(separatedBy: CharacterSet(charactersIn: ",\n"))
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                            Task {
                                await store.editClip(id: clip.id) { pin in
                                    for tag in tags where !pin.tags.contains(tag) { pin.tags.append(tag) }
                                }
                            }
                        }
                        Divider()
                        ForEach(Set(store.clips.flatMap(\.tags) + (clip.visual?.labels ?? [])).sorted(), id: \.self) { name in
                            Button(name, systemImage: clip.tags.contains(name) ? "checkmark" : "tag") { toggle(name) }
                        }
                    }
                    if !store.folders.isEmpty && clip.trashedAt == nil { MembershipMenu(store: store, clip: clip) }
                    Button("Share Pins…", systemImage: "square.and.arrow.up") { sharingPin = true }
                    Menu("Copy", systemImage: "doc.on.doc") {
                        Button("Item Link") { copy("mypins://item/" + clip.id.uuidString) }
                        Button("Reference for Agent") { copy(Clip.agentReferences([clip])) }
                        if let file = clip.media.first?.filename { Button("Filename") { copy(file) } }
                        if let text = clip.visual?.text, !text.isEmpty { Button("Recognized Text") { copy(text) } }
                    }
                    if let media = clip.media.first {
                        Button("Open Attachment With…") {
                            Task {
                                guard let url = await store.decryptedMediaTempURL(for: media) else { return }
                                let panel = NSOpenPanel()
                                panel.allowedContentTypes = [.application]
                                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                                panel.prompt = "Open With"
                                guard panel.runModal() == .OK, let app = panel.url, store.isUnlocked else { return }
                                do { _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) }
                                catch { NSAlert(error: error).runModal() }
                            }
                        }
                    }
                }
                Divider()
                Button(LocalizedStringKey(clip.trashedAt == nil ? "Move to Trash" : "Restore"), systemImage: clip.trashedAt == nil ? "trash" : "arrow.uturn.backward") {
                    if clip.trashedAt == nil { trash = [clip.id] }
                    else { Task { await store.editClip(id: clip.id) { $0.trashedAt = nil } } }
                }
            }
            .trashRequest($trash, store: store)
            .pinTransferSheet($transfer, store: store)
            .snapshotConfirmation($captureWebsite, clip: clip, store: store)
            .renamePinsSheet($renameSelection, store: store)
            .sheet(isPresented: $sharingPin) { ShareOriginals(store: store, pins: [clip]) }
            .sheet(isPresented: $editing) { PinEditor(store: store, pins: [clip]) }
            .newFolderAlert(visible: $showsNewFolder, name: $newFolderName, choose: move)
    }

    private func move(to folder: String?) {
        Task { await store.moveClip(clip, toFolder: folder) }
    }
}
