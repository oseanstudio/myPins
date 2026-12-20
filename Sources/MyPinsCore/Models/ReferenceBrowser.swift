// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import QuickLook
import NaturalLanguage
import QuickLookThumbnailing
import UniformTypeIdentifiers

public struct ReferenceItem: Identifiable, Sendable {
    public let id: URL
    public let title: String
    public let folders: [String]
    public let tags: [String]

    private struct EagleFolder: Decodable {
        let id, name: String
        let children: [EagleFolder]?
    }
    private struct EagleLibrary: Decodable { let folders: [EagleFolder] }
    private struct EagleItem: Decodable {
        let name: String
        let folders, tags: [String]?
        let isDeleted: Bool?
    }
    public static func matches(_ items: [Self], query: String, byMeaning: Bool) throws -> [Self] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return items }
        let model = byMeaning ? NLEmbedding.sentenceEmbedding(for: .english) : nil
        let target = model?.vector(for: phrase)
        var direct = [Self]()
        var scores = [(Self, Double)]()
        for item in items {
            try Task.checkCancellation()
            let text = ([item.title] + item.tags + item.folders).joined(separator: " ")
            if text.localizedCaseInsensitiveContains(phrase) { direct.append(item); continue }
            guard let target, let vector = model?.vector(for: String(text.prefix(768))) else { continue }
            var dot = 0.0, left = 0.0, right = 0.0
            for (a,b) in zip(target, vector) {
                dot += a*b; left += a*a; right += b*b
            }
            scores.append((item, dot / max(sqrt(left*right), 0.000001)))
        }
        return direct + scores.sorted { $0.1 > $1.1 }.prefix(50).map(\.0)
    }

    static func acceptsCopies(_ folder: URL) -> Bool {
        let path = folder.resolvingSymlinksInPath()
        return folder.isFileURL && !path.pathComponents.contains { $0.lowercased().hasSuffix(".library") || $0.lowercased().hasSuffix(".info") }
            && !FileManager.default.fileExists(atPath: path.appendingPathComponent("metadata.json").path)
            && (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }

    static func copy(_ file: URL, to folder: URL) throws -> URL {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard acceptsCopies(folder), file.isFileURL,
              let type = UTType(filenameExtension: file.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio)
                || type.conforms(to: .pdf) || ["txt","md","markdown"].contains(file.pathExtension.lowercased()),
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink == false else { throw CocoaError(.fileWriteNoPermission) }
        let target = folder.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: target)
        return target
    }

    public static func scan(_ root: URL, readFinderTags: Bool = true) throws -> [Self] {
        let fm = FileManager.default
        func metadata<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
            guard let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
                  info.isSymbolicLink != true, info.isRegularFile == true, (info.fileSize ?? 0) < 16_000_000,
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        var paths: [String:String] = [:]
        func visit(_ folders: [EagleFolder], parent: String) {
            for folder in folders {
                let path = parent + folder.name
                paths[folder.id] = path
                visit(folder.children ?? [], parent: path + "/")
            }
        }
        let library = metadata(EagleLibrary.self, at: root.appendingPathComponent("metadata.json"))
        if let library { visit(library.folders, parent: "") }
        let eagle = library != nil || root.pathExtension.lowercased() == "library"
        let source = eagle ? root.appendingPathComponent("images") : root
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        guard try source.resourceValues(forKeys: keys).isSymbolicLink != true,
              let files = fm.enumerator(at: source, includingPropertiesForKeys: Array(keys),
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var items: [Self] = []
        for case let url as URL in files {
            try Task.checkCancellation()
            guard let attrs = try? url.resourceValues(forKeys: keys), attrs.isSymbolicLink != true else {
                files.skipDescendants()
                continue
            }
            guard attrs.isRegularFile == true, let type = UTType(filenameExtension: url.pathExtension),
                  type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .pdf)
                    || type.conforms(to: .audio) || ["md", "txt", "markdown"].contains(url.pathExtension.lowercased()) else { continue }
            let dir = url.deletingLastPathComponent()
            if eagle {
                guard dir.pathExtension == "info", !url.deletingPathExtension().lastPathComponent.hasSuffix("_thumbnail"),
                      let item = metadata(EagleItem.self, at: dir.appendingPathComponent("metadata.json")),
                      item.isDeleted != true else { continue }
                items.append(Self(id: url, title: item.name, folders: (item.folders ?? []).compactMap { paths[$0] }, tags: item.tags ?? []))
            } else {
                let relative = dir.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                var tags = [String]()
                #if os(macOS)
                if readFinderTags { tags = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? [] }
                #endif
                items.append(Self(id: url, title: url.lastPathComponent, folders: relative.isEmpty ? [] : [relative], tags: tags))
            }
        }
        return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

private struct ReferencePreview: View {
    let file: URL
    @State private var reload = UUID()
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else { Image(systemName: "doc").foregroundStyle(.secondary) }
        }
        .frame(height: 128).clipShape(.rect(cornerRadius: 9))
        .contextMenu {
            Button("Refresh Thumbnail", systemImage: "arrow.clockwise") { reload = UUID() }
        }
        .task(id: reload) {
            image = nil
            let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 320, height: 256), scale: 1, representationTypes: .thumbnail)
            let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
            if !Task.isCancelled { image = result }
        }
    }
}

public struct ReferenceBrowser<PickerView: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ClipStore
    let picker: (Binding<Bool>, @escaping ([URL]) -> Void) -> PickerView
    @State private var copying = false
    @State private var choosing = false
    @State private var bookmarks: [Data] = []
    @State private var folder: URL?
    @State private var scoped = false
    @State private var items: [ReferenceItem] = []
    @State private var search = ""
    @State private var byMeaning = false
    @State private var results: [ReferenceItem] = []
    @State private var searching = false
    @State private var scanID = UUID()
    private struct Request: Equatable {
        let id: UUID
        let search: String
        let meaning: Bool
        let collection: String?
    }
    private var request: Request { Request(id: scanID, search: search, meaning: byMeaning, collection: collection) }
    @State private var collection: String?
    @State private var preview: URL?
    @State private var editingNote: ReferenceItem?
    @State private var status = ""
    @State private var importing: Task<Void, Never>?
    @State private var confirming = false
    @State private var refresh = UUID()
    @AppStorage("readFinderTags") private var readFinderTags = true
    private var key: String { "referenceSources." + VaultCrypto.sha256Hex(Data((store.vaultStatus?.vaultURL.path ?? "").utf8)) }

    public init(store: ClipStore, @ViewBuilder picker: @escaping (Binding<Bool>, @escaping ([URL]) -> Void) -> PickerView) {
        self.store = store
        self.picker = picker
    }
    private func resolve(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withoutUI], bookmarkDataIsStale: &stale)
    }
    private func close() {
        if scoped { folder?.stopAccessingSecurityScopedResource() }
        scoped = false
        folder = nil
        items = []
        results = []
        scanID = UUID()
        search = ""
        collection = nil
        status = ""
    }
    private func open(_ urls: [URL]) {
        guard let url = urls.first else { return }
        close()
        scoped = url.startAccessingSecurityScopedResource()
        do {
            let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            bookmarks.removeAll { resolve($0) == url }
            bookmarks.insert(data, at: 0)
            UserDefaults.standard.set(bookmarks, forKey: key)
            folder = url
            refresh = UUID()
        } catch { if scoped { url.stopAccessingSecurityScopedResource(); scoped = false }; status = error.localizedDescription }
    }
    private func save(_ item: ReferenceItem) async {
        do {
            status = "Saving…"
            let attachment = try await Task.detached { try PinAttachment.load(from: item.id) }.value
            let result = await store.savePost(rawURL: Clip.clipboardFileURL, tags: item.tags,
                folder: store.selectedFolder ?? item.folders.first, attachedFile: attachment)
            status = result == nil ? (store.lastError ?? "Please try again.") : "Saved " + item.title
        } catch { status = error.localizedDescription }
    }

    private func addFiles(_ urls: [URL]) {
        guard let folder, importing == nil else { return }
        importing = Task {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
                importing = nil
            }
            var copied = 0
            for url in urls {
                if Task.isCancelled { break }
                if (try? await Task.detached(priority: .utility) { try ReferenceItem.copy(url, to: folder) }.value) != nil {
                    copied += 1
                }
            }
            guard !Task.isCancelled else { refresh = UUID(); return }
            copyMessage = "\(copied) copied, \(urls.count - copied) skipped"
            refresh = UUID()
        }
    }
    @State private var copyMessage = ""

    private func importFiles() {
        let selection = filtered
        let destination = store.selectedFolder
        importing = Task {
            defer { importing = nil }
            var saved = 0, skipped = 0, failed = 0
            do {
                guard let snapshot = try await store.basicClipsArchive() else { return }
                var hashes = Set(snapshot.clips.flatMap { $0.media.map(\.sha256) })
                for (i, item) in selection.enumerated() {
                    guard !Task.isCancelled, store.isUnlocked else { break }
                    status = "Importing \(i + 1) of \(selection.count)"
                    do {
                        let attachment = try await Task.detached { try PinAttachment.load(from: item.id) }.value
                        let hash = VaultCrypto.sha256Hex(attachment.data)
                        if hashes.contains(hash) { skipped += 1; continue }
                        guard !Task.isCancelled, let clip = await store.savePost(rawURL: Clip.clipboardFileURL,
                            tags: item.tags, folder: destination ?? item.folders.first, attachedFile: attachment)
                        else { failed += 1; continue }
                        await store.editClip(id: clip.id) { pin in
                            pin.title = item.title
                            if destination == nil { pin.additionalFolders = Array(item.folders.dropFirst()) }
                        }
                        hashes.insert(hash)
                        saved += 1
                    } catch { failed += 1 }
                }
                status = "\(saved) saved · \(skipped) duplicates · \(failed) failed"
            } catch { status = error.localizedDescription }
        }
    }

    private var filtered: [ReferenceItem] { results }
    public var body: some View {
        NavigationStack {
            VStack {
                HStack {
                    Menu {
                        Button("Connect Folder or Eagle Library", systemImage: "folder.badge.plus") { choosing = true }
                        ForEach(bookmarks, id: \.self) { data in
                            if let url = resolve(data) { Button(url.lastPathComponent) { open([url]) } }
                        }
                        if folder != nil {
                            if let folder, ReferenceItem.acceptsCopies(folder) {
                                Button("Copy Files Here…", systemImage: "doc.on.doc") { copying = true }
                            }
                            Toggle("Search by Meaning", isOn: $byMeaning)
                            #if os(macOS)
                            if let folder, ReferenceItem.acceptsCopies(folder) {
                                Toggle("Read Finder Tags", isOn: $readFinderTags)
                            }
                            #endif
                            Button("Refresh") { refresh = UUID() }
                            Button("Disconnect", role: .destructive) {
                                bookmarks.removeAll { resolve($0) == folder }
                                UserDefaults.standard.set(bookmarks, forKey: key)
                                close()
                            }
                        }
                    } label: { Label(folder?.lastPathComponent ?? AppLanguage.text("Folders"), systemImage: "folder") }
                    .disabled(importing != nil)
                    Spacer()
                    if importing != nil {
                        Button("Stop") { importing?.cancel() }
                    } else if searching { ProgressView().controlSize(.small) }
                    else if !filtered.isEmpty {
                        Button("Import All") { confirming = true }
                            .disabled(store.isBusy)
                            .confirmationDialog("Import \(filtered.count) matching files? Duplicate files will be skipped.", isPresented: $confirming, titleVisibility: .visible) {
                                Button("Import") { importFiles() }
                            }
                    }
                    Picker("Collection", selection: $collection) {
                        Text("All").tag(nil as String?)
                        ForEach(Set(items.flatMap(\.folders)).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                    }.pickerStyle(.menu).labelsHidden()
                }.padding(.horizontal)
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                if folder == nil {
                    ContentUnavailableView {
                        Label("Connected Folders", systemImage: "folder.badge.plus")
                    } description: {
                        Text("Browse files in place. Only pins you add are copied into your library.")
                    } actions: {
                        Button("Connect Folder or Eagle Library") { choosing = true }
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 138))]) {
                            ForEach(filtered) { item in
                                VStack {
                                    Button { preview = item.id } label: { ReferencePreview(file: item.id).id(refresh) }.buttonStyle(.plain)
                                    HStack {
                                        Text(item.title).lineLimit(1).font(.caption)
                                        Spacer()
                                        if ["md", "markdown", "txt"].contains(item.id.pathExtension.lowercased()),
                                           item.id.deletingLastPathComponent().pathExtension != "info" {
                                            Button("Edit Note", systemImage: "pencil") { editingNote = item }
                                                .labelStyle(.iconOnly).disabled(importing != nil)
                                        }
                                        Button("Save Pin", systemImage: "plus.circle") { Task { await save(item) } }
                                            .labelStyle(.iconOnly).disabled(store.isBusy || importing != nil)
                                    }
                                }
                            }
                        }.padding()
                    }
                }
            }
            .navigationTitle("References")
            .fileImporter(isPresented: $copying, allowedContentTypes: [.image, .movie, .audio, .pdf, .plainText], allowsMultipleSelection: true) { result in
                do { addFiles(try result.get()) } catch { status = error.localizedDescription }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard importing == nil, urls.count == 1, let root = urls.first, root.isFileURL,
                      (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
                open(urls)
                return true
            }
            .searchable(text: $search)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editingNote) { item in ConnectedNoteEditor(file: item.id) }
            .quickLookPreview($preview)
            .background { picker($choosing, open).frame(width: 0, height: 0) }
            .onAppear {
                bookmarks = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
                if folder == nil, let data = bookmarks.first, let url = resolve(data) { open([url]) }
            }
            .onDisappear { importing?.cancel(); close() }
            .task(id: request) {
                let input = request
                searching = true
                results = []
                defer { if input == request { searching = false } }
                if !input.search.isEmpty { try? await Task.sleep(for: .milliseconds(240)) }
                guard !Task.isCancelled else { return }
                let snapshot = items
                let work = Task.detached(priority: .userInitiated) {
                    let scope = snapshot.filter { item in input.collection.map { item.folders.contains($0) } ?? true }
                    return try ReferenceItem.matches(scope, query: input.search, byMeaning: input.meaning)
                }
                let matches = try? await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled && request == input { results = matches ?? [] }
            }
            .onChange(of: readFinderTags) { _, _ in refresh = UUID() }
            .task(id: refresh) {
                guard let folder else { return }
                status = "Reading folder…"
                do {
                    let includeTags = readFinderTags
                    let scan = Task.detached(priority: .userInitiated) {
                        try ReferenceItem.scan(folder, readFinderTags: includeTags)
                    }
                    let result = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                    guard !Task.isCancelled, folder == self.folder else { return }
                    items = result
                    scanID = UUID()
                    status = copyMessage.isEmpty ? "\(items.count) items" : copyMessage
                    copyMessage = ""
                } catch { if !Task.isCancelled { status = error.localizedDescription } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 480)
        #endif
    }
}
