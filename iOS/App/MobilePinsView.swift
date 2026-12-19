// SPDX-License-Identifier: AGPL-3.0-or-later

import AVKit
import MyPinsCore
import QuickLook
import SwiftUI

struct MobilePinsView: View {
    @ObservedObject var library: MobileLibrary
    @ObservedObject var store: ClipStore
    let chooseFolder: () -> Void
    @AppStorage("mobileGalleryMode") private var mode = GalleryViewMode.masonry
    @AppStorage("mobileThumbnailSize") private var thumbnailSize = 145.0
    @AppStorage("mobileCanvas") private var canvas = false
    @State private var showsComposer = false

    var body: some View {
        if store.isUnlocked {
            pins
        } else if store.vaultStatus != nil || store.lastError != nil {
            MobileUnlockView(library: library, store: store, chooseFolder: chooseFolder)
        } else {
            ProgressView("Opening library…")
        }
    }

    private var pins: some View {
        VStack(spacing: 0) {
            if canvas {
                MobileCanvas(store: store)
            } else {
                GalleryControls(mode: $mode, size: $thumbnailSize)
                if mode == .list {
                    list
                } else {
                    PinGallery(store: store, mode: mode, size: thumbnailSize) { clip, thumbnail in
                        NavigationLink(value: clip.id) {
                            VStack(spacing: 0) {
                                thumbnail
                                HStack {
                                    Text(clip.displayTitle).font(.subheadline).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if clip.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                                }
                                .padding(.horizontal, 8).frame(height: 36)
                            }
                            .background(.quaternary.opacity(0.4))
                            .clipShape(.rect(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .overlay {
            if !canvas && store.clips.isEmpty {
                if store.searchQuery.isEmpty, store.selectedFolder == nil, store.selectedFilter == .all {
                    ContentUnavailableView {
                        Label("No Pins Yet", systemImage: "pin")
                    } description: {
                        Text(library.isLocal ? "In iCloud Drive, select the circle beside myPins using … → Select. Or drag the folder here from Files." : "Save a link, note, or file to get started.")
                    } actions: {
                        if library.isLocal {
                            Button("Open myPins in iCloud Drive", action: chooseFolder)
                        }
                    }
                } else {
                    ContentUnavailableView("No Matching Pins", systemImage: "magnifyingglass")
                }
            }
        }
        .searchable(text: $store.searchQuery, prompt: "Search pins")
        .task(id: store.searchQuery) {
            do {
                try await Task.sleep(for: .milliseconds(150))
                try await store.reloadSearchResults()
            } catch is CancellationError {
                return
            } catch {
                await library.refresh()
            }
        }
        .refreshable { await library.refresh() }
        .navigationDestination(for: UUID.self) { id in
            if let clip = store.clips.first(where: { $0.id == id }) {
                MobilePinDetail(clip: clip, store: store)
            } else {
                ContentUnavailableView("Pin Unavailable", systemImage: "pin.slash")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(canvas ? "Library" : "Canvas", systemImage: canvas ? "square.grid.2x2" : "rectangle.on.rectangle.angled") {
                    canvas.toggle()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                filters
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add Pin", systemImage: "plus") { showsComposer = true }
            }
        }
        .onChange(of: store.selectedFolder) { _, _ in reload() }
        .onChange(of: store.selectedFilter) { _, _ in reload() }
        .sheet(isPresented: $showsComposer) { MobilePinComposer(library: library) }
    }

    private var list: some View {
        List(store.clips) { clip in
            NavigationLink(value: clip.id) {
                HStack(spacing: 12) {
                    Image(systemName: symbol(for: clip))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(.tint.opacity(0.12), in: .rect(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.displayTitle).font(.body.weight(.medium)).lineLimit(2)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                if let folder = clip.folder {
                                    Label(folder, systemImage: "folder").lineLimit(1)
                                }
                                Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                            }
                            Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    if clip.isFavorite {
                        Spacer(minLength: 4)
                        Image(systemName: "heart.fill").foregroundStyle(.pink)
                            .accessibilityLabel("Favorite")
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .listStyle(.plain)
    }

    private var filters: some View {
        Menu("Filter Pins", systemImage: "line.3.horizontal.decrease.circle") {
            Picker("Show", selection: $store.selectedFilter) {
                ForEach(ClipFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
            }
            if !store.folders.isEmpty {
                Picker("Folder", selection: $store.selectedFolder) {
                    Text("All Folders").tag(nil as String?)
                    ForEach(store.folders, id: \.self) { folder in Text(folder).tag(folder as String?) }
                }
            }
        }
    }

    private func reload() {
        Task { try? await store.reloadSearchResults() }
    }

    private func symbol(for clip: Clip) -> String {
        switch clip.media.first?.kind {
        case .image: "photo"
        case .video: "play.rectangle"
        case .audio: "waveform"
        case .document: "doc"
        case nil: clip.url == Clip.clipboardTextURL ? "text.alignleft" : "link"
        }
    }
}

private struct MobileUnlockView: View {
    @ObservedObject var library: MobileLibrary
    @ObservedObject var store: ClipStore
    let chooseFolder: () -> Void
    @State private var code = ""
    @State private var usePassphrase = false
    @State private var unlocking = false
    @State private var manual = false
    @State private var fingerprint: String?
    @State private var pairingError: String?

    private func pair() async {
        guard !library.isLocal, let folder = store.vaultStatus?.vaultURL else { return }
        while !Task.isCancelled && !store.isUnlocked && !manual {
            do {
                let session = try await DevicePairing(in: folder)
                fingerprint = session.request.fingerprint
                pairingError = nil
                do {
                    while !Task.isCancelled && session.request.active && !manual && !store.isUnlocked {
                        try await Task.sleep(for: .seconds(3))
                        if let value = try await session.approvedKey() {
                            guard !Task.isCancelled, library.store === store, !manual else { break }
                            await library.unlock(with: value)
                            break
                        }
                    }
                } catch {
                    await session.request.finish()
                    throw error
                }
                await session.request.finish()
            } catch {
                if Task.isCancelled { return }
                fingerprint = nil
                pairingError = "Waiting for iCloud Drive. " + error.localizedDescription
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    var body: some View {
        Form {
            if !library.isLocal && !manual {
                Section("Connect with your Mac") {
                    Label("Waiting for approval", systemImage: "icloud")
                    if let fingerprint {
                        Text(fingerprint).font(.title2.monospaced().bold())
                    }
                    Text("Open myPins Settings on your Mac and approve the matching device. Your library will open automatically.")
                    if let pairingError { Text(pairingError).foregroundStyle(.secondary) }
                    Button("Other Unlock Options") { manual = true }
                }
                .task(id: store.vaultStatus?.vaultURL) { await pair() }
            } else {
                Section {
                    SecureField(usePassphrase ? "Sync Passphrase" : "iPhone Setup Code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { strings in
                        guard !unlocking, let pasted = strings.first else { return }
                        code = pasted
                        let value = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !usePassphrase, Data(base64Encoded: value)?.count == 32 else { return }
                        unlocking = true
                        Task {
                            defer { unlocking = false }
                            await library.unlock(with: value)
                        }
                    }
                    Button("Unlock Library", systemImage: "lock.open") {
                        let value = code
                        unlocking = true
                        Task {
                            defer { unlocking = false }
                            if usePassphrase { await library.unlock(withPassphrase: value) }
                            else { await library.unlock(with: value) }
                        }
                    }
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || unlocking)
                } header: {
                    Text("Unlock Your Library")
                } footer: {
                    Text("On your Mac, choose Settings → myPins on iPhone → Copy iPhone Setup Code. Tap Paste here to connect once. This device will remember the folder and reopen it automatically.")
                }

                if store.vaultStatus?.hasPassphraseBackup == true {
                    Toggle("Use Sync Passphrase", isOn: $usePassphrase)
                }
                if !library.isLocal {
                    Button("Connect with Mac") { manual = false }
                }
            }
            Button("Choose Another Folder", action: chooseFolder)
            if !library.isLocal {
                Button("Use On-Device Library") { Task { await library.useLocal() } }
            }
            if let error = store.lastError, library.error == nil {
                Text(error).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MobilePinComposer: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: MobileLibrary
    @State private var text = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Link or note", text: $text, axis: .vertical).lineLimit(5...10)
                PasteButton(payloadType: String.self) { strings in text = strings.first ?? "" }
                if let error = library.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("New Pin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            defer { saving = false }
                            if await library.save(text: text) { dismiss() }
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
        }
    }
}

private struct MobilePinDetail: View {
    let clip: Clip
    @ObservedObject var store: ClipStore

    private var source: URL? {
        guard let url = URL(string: clip.url), ["http", "https"].contains(url.scheme ?? ""),
              let host = url.host, host != "clipboard.local" else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(clip.displayTitle).font(.largeTitle.bold()).textSelection(.enabled)
                Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                    .font(.subheadline).foregroundStyle(.secondary)
                if let folder = clip.folder {
                    Label(folder, systemImage: "folder").font(.subheadline)
                }
                if let source {
                    Link(destination: source) { Label("Open Original", systemImage: "arrow.up.right") }
                        .buttonStyle(.bordered)
                }
                if !clip.postText.isEmpty, clip.postText != clip.displayTitle {
                    Text(clip.postText).textSelection(.enabled)
                }
                if !clip.notes.isEmpty { Text(clip.notes).textSelection(.enabled) }
                ForEach(clip.media) { media in
                    MobileMediaView(media: media, store: store)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(clip.isFavorite ? "Remove Favorite" : "Add Favorite", systemImage: clip.isFavorite ? "heart.fill" : "heart") {
                Task { await store.toggleFavorite(clip) }
            }
        }
    }
}

private struct MobileMediaView: View {
    let media: ArchivedMedia
    let store: ClipStore
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var preview: URL?
    @State private var tries = 0
    @State private var unavailable = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel(media.altText ?? media.filename ?? "Saved image")
            } else if let player {
                VideoPlayer(player: player)
                    .frame(height: media.kind == .audio ? 88 : 240)
            } else if let file {
                Button(media.filename ?? "Preview Attachment", systemImage: "doc") { preview = file }
            } else if unavailable {
                Button("Retry Attachment", systemImage: "arrow.clockwise") {
                    unavailable = false
                    tries += 1
                }
            } else {
                ProgressView("Loading attachment…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: tries) {
            if media.kind == .image,
               let data = try? await store.loadDecryptedMediaBytes(for: media),
               let decoded = UIImage(data: data) {
                image = decoded
            } else if let url = await store.decryptedMediaTempURL(for: media) {
                if media.kind == .video || media.kind == .audio { player = AVPlayer(url: url) }
                else { file = url }
            } else {
                unavailable = true
            }
        }
        .quickLookPreview($preview)
    }
}
