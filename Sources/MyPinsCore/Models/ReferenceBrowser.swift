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
    public var addedAt: Date? = nil

    private struct EagleFolder: Decodable {
        let id, name: String
        let children: [EagleFolder]?
    }
    private struct EagleLibrary: Decodable { let folders: [EagleFolder] }
    private struct EagleItem: Decodable {
        let name: String
        let folders, tags: [String]?
        let isDeleted: Bool?
        let btime: Double?

        var addedAt: Date? {
            guard let btime, btime.isFinite, btime > 0, btime < 32_503_680_000_000 else { return nil }
            return Date(timeIntervalSince1970: btime / 1000)
        }
    }
    public static func matches(_ items: [Self], query: String, byMeaning: Bool,
                               imageTerms: [URL: String] = [:], limit: Int = 50) throws -> [Self] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return items }
        let model = byMeaning ? NLEmbedding.sentenceEmbedding(for: .english) : nil
        let target = model?.vector(for: phrase)
        var direct = [Self]()
        var scores = [(Self, Double)]()
        for item in items {
            try Task.checkCancellation()
            let terms = byMeaning ? imageTerms[item.id] ?? "" : ""
            let text = ([item.title] + item.tags + item.folders + [terms]).joined(separator: " ")
            if text.localizedCaseInsensitiveContains(phrase) { direct.append(item); continue }
            guard let target, let vector = model?.vector(for: String(text.prefix(768))) else { continue }
            var dot = 0.0, left = 0.0, right = 0.0
            for (a,b) in zip(target, vector) {
                dot += a*b; left += a*a; right += b*b
            }
            scores.append((item, dot / max(sqrt(left*right), 0.000001)))
        }
        guard byMeaning else { return direct }
        let count = MeaningLimit.value(limit)
        return direct + scores.sorted { $0.1 > $1.1 }.prefix(count).map(\.0)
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
        try inventory(root, readFinderTags: readFinderTags).items
    }

    struct Inventory: Sendable {
        var items: [ReferenceItem]
        var folders: [String]
        var acceptsChanges: Bool
    }

    static func inventory(_ root: URL, readFinderTags: Bool = true) throws -> Inventory {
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
        var folders = Set(paths.values)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .isPackageKey]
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
            if attrs.isDirectory == true, !eagle {
                if attrs.isPackage == true || ["info", "library"].contains(url.pathExtension.lowercased()) {
                    files.skipDescendants()
                } else {
                    folders.insert(url.pathComponents.suffix(files.level).joined(separator: "/"))
                }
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
                items.append(Self(id: url, title: item.name, folders: (item.folders ?? []).compactMap { paths[$0] },
                                  tags: item.tags ?? [], addedAt: item.addedAt))
            } else {
                let relative = dir.pathComponents.suffix(max(0, files.level - 1)).joined(separator: "/")
                var tags = [String]()
                #if os(macOS)
                if readFinderTags { tags = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? [] }
                #endif
                items.append(Self(id: url, title: url.lastPathComponent, folders: relative.isEmpty ? [] : [relative], tags: tags))
            }
        }
        return Inventory(items: items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending },
                         folders: folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                         acceptsChanges: !eagle && acceptsCopies(root))
    }
}

private struct ReferencePreview: View {
    let file: URL
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else { Image(systemName: "doc").foregroundStyle(.secondary) }
        }
        .frame(height: 128).clipShape(.rect(cornerRadius: 9))
        .task(id: file) {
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
    @State private var analyzer = ReferenceSearch()
    @State private var progressLabel = ""
    @AppStorage("meaningMatchLimit") private var matchLimit = 50
    @State private var results: [ReferenceItem] = []
    @State private var searching = false
    @State private var scanID = UUID()
    private struct Request: Equatable {
        let id: UUID
        let search: String
        let meaning: Bool
        let limit: Int
        let collection: String?
    }
    private var request: Request { Request(id: scanID, search: search, meaning: byMeaning, limit: matchLimit, collection: collection) }
    @State private var collection: String?
    @State private var folders = [String]()
    @State private var writable = false
    @State private var moves = [[ReferenceFiles.Move]]()
    @State private var selecting = false
    @State private var selected = Set<URL>()
    @State private var renameItems = [ReferenceItem]()
    @State private var naming = false
    @State private var newName = ""
    @State private var dragToken = UUID()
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
        analyzer = ReferenceSearch()
        writable = false
        moves = []
        selecting = false
        selected = []
        renameItems = []
        dragToken = UUID()
        folders = []
        copyMessage = ""
        refresh = UUID()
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
                folder: store.selectedFolder ?? item.folders.first, attachedFile: attachment,
                importedAt: item.addedAt, importedCollections: store.selectedFolder == nil ? Array(item.folders.dropFirst()) : [])
            status = result == nil ? (store.lastError ?? "Please try again.") : "Saved " + item.title
        } catch { status = error.localizedDescription }
    }

    private func addFiles(_ urls: [URL]) {
        guard let folder, writable, importing == nil else { return }
        let path = collection
        importing = Task {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
                importing = nil
            }
            var copied = 0
            for url in urls {
                if Task.isCancelled { break }
                status = "\(copied) of \(urls.count) copied"
                if (try? await Task.detached(priority: .utility) {
                    let target = try ReferenceFiles(root: folder).directory(path)
                    return try ReferenceItem.copy(url, to: target)
                }.value) != nil {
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

    private enum Change: Sendable {
        case create(String, String?)
        case move(ReferenceItem, String?)
        case undo([ReferenceFiles.Move])
    }

    private func change(_ action: Change) {
        guard let folder, writable, importing == nil else { return }
        importing = Task {
            defer { importing = nil }
            let work = Task.detached(priority: .userInitiated) { () throws -> ([ReferenceFiles.Move], String?) in
                let scope = folder.startAccessingSecurityScopedResource()
                defer { if scope { folder.stopAccessingSecurityScopedResource() } }
                let files = ReferenceFiles(root: folder)
                switch action {
                case let .create(name, parent):
                    return ([], try files.create(name, under: parent))
                case let .move(item, path):
                    return ([try files.move(item, into: path)], nil)
                case let .undo(move):
                    try files.undo(move)
                    return ([], nil)
                }
            }
            do {
                let (move, created) = try await work.value
                guard folder == self.folder, !Task.isCancelled else { return }
                if !move.isEmpty { moves.append(move) }
                if case .undo = action { _ = moves.popLast() }
                if let created {
                    if !folders.contains(created) { folders.append(created) }
                    collection = created
                }
                refresh = UUID()
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }

    private func startNaming() {
        newName = ""
        naming = true
    }

    @ViewBuilder private var fileCommands: some View {
        Button("Copy Files Here…", systemImage: "doc.on.doc") { copying = true }
        Button("New Folder…", systemImage: "folder.badge.plus") { startNaming() }
        #if os(macOS)
        Button("Paste Files", systemImage: "doc.on.clipboard") {
            let files = NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !files.isEmpty { addFiles(files) }
        }.keyboardShortcut("v", modifiers: .command)
        #else
        PasteButton(payloadType: URL.self) { urls in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { addFiles(files) }
        }
        #endif
        if let move = moves.last {
            Button("Undo", systemImage: "arrow.uturn.backward") { change(.undo(move)) }
                .keyboardShortcut("z", modifiers: .command)
        }
    }

    private func dragID(_ item: ReferenceItem) -> String {
        dragToken.uuidString + ":" + VaultCrypto.sha256Hex(Data(item.id.path.utf8))
    }

    private func destination(_ path: String?, title: String) -> some View {
        Button { collection = path } label: {
            Label(title, systemImage: path == collection ? "folder.fill" : "folder").lineLimit(1)
        }
        .dropDestination(for: String.self) { values, _ in
            guard importing == nil, values.count == 1, let token = values.first,
                  token.hasPrefix(dragToken.uuidString + ":"),
                  let item = items.first(where: { dragID($0) == token }),
                  item.folders.first != path else { return false }
            change(.move(item, path))
            return true
        }
    }

    private func rename(_ base: String) async -> String? {
        guard let folder, writable, importing == nil else { return "Folder unavailable." }
        let files = renameItems
        do {
            let changes = try await Task.detached(priority: .userInitiated) {
                let scope = folder.startAccessingSecurityScopedResource()
                defer { if scope { folder.stopAccessingSecurityScopedResource() } }
                return try ReferenceFiles(root: folder).rename(files, base: base)
            }.value
            guard self.folder == folder else { return nil }
            if !changes.isEmpty { moves.append(changes) }
            selected = []
            selecting = false
            refresh = UUID()
            return nil
        } catch { return error.localizedDescription }
    }

    private var selectionBar: some View {
        HStack {
            Button("Cancel") { selected = []; selecting = false }
            Spacer()
            Button(LocalizedStringKey(selected.count == filtered.count ? "Clear" : "Select All")) {
                selected = selected.count == filtered.count ? [] : Set(filtered.map(\.id))
            }
            Button {
                renameItems = filtered.filter { selected.contains($0.id) }
            } label: {
                Text(AppLanguage.text("Rename") + " (\(selected.count))")
            }.buttonStyle(.borderedProminent).disabled(selected.isEmpty || searching)
        }.padding(.horizontal)
    }

    private var destinations: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack {
                Button("Select", systemImage: "checkmark.circle") { selecting = true }
                    .disabled(filtered.isEmpty || searching)
                destination(nil, title: folder?.lastPathComponent ?? AppLanguage.text("All"))
                ForEach(folders, id: \.self) { path in destination(path, title: path) }
                Button("New Folder…", systemImage: "folder.badge.plus") { startNaming() }
                    .labelStyle(.iconOnly)
            }.buttonStyle(.bordered).padding(.horizontal)
        }.frame(height: 42).disabled(importing != nil)
    }

    @ViewBuilder private func thumbnail(_ item: ReferenceItem) -> some View {
        let tile = Button { preview = item.id } label: {
            ReferencePreview(file: item.id).id(refresh)
        }.buttonStyle(.plain)
        if selecting {
            Button {
                if !selected.insert(item.id).inserted { selected.remove(item.id) }
            } label: {
                ReferencePreview(file: item.id).id(refresh)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).symbolRenderingMode(.palette).foregroundStyle(Color.accentColor, Color.white)
                            .background(.regularMaterial, in: Circle()).padding(6)
                    }
            }.buttonStyle(.plain).accessibilityLabel(item.title)
                .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
                .contextMenu {
                    Button("Rename", systemImage: "text.cursor") {
                        renameItems = selected.contains(item.id) ? filtered.filter { selected.contains($0.id) } : [item]
                    }
                }
        } else if writable {
            tile.draggable(dragID(item))
                .contextMenu {
                    Button("Rename", systemImage: "pencil") { renameItems = [item] }
                    Menu("Move to Folder", systemImage: "folder") {
                        if item.folders.first != nil, let folder {
                            Button(folder.lastPathComponent) { change(.move(item, nil)) }
                        }
                        ForEach(folders.filter { $0 != item.folders.first }, id: \.self) { path in
                            Button(path) { change(.move(item, path)) }
                        }
                    }
                    Button("Refresh Thumbnail", systemImage: "arrow.clockwise") { refresh = UUID() }
                }
        } else { tile.contextMenu { Button("Refresh Thumbnail", systemImage: "arrow.clockwise") { refresh = UUID() } } }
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
                            if writable { fileCommands }
                            Toggle("Search by Meaning", isOn: $byMeaning)
                            if byMeaning { MeaningLimitPicker() }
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
                    else if !filtered.isEmpty && !selecting {
                        Button("Import All") { confirming = true }
                            .disabled(store.isBusy)
                            .confirmationDialog("Import \(filtered.count) matching files? Duplicate files will be skipped.", isPresented: $confirming, titleVisibility: .visible) {
                                Button("Import") { importFiles() }
                            }
                    }
                    Picker("Collection", selection: $collection) {
                        Text("All").tag(nil as String?)
                        ForEach(folders, id: \.self) { Text($0).tag(Optional($0)) }
                    }.pickerStyle(.menu).labelsHidden()
                }.padding(.horizontal)
                if selecting { selectionBar } else if writable { destinations }
                if !progressLabel.isEmpty {
                    HStack {
                        Text(verbatim: progressLabel).font(.caption)
                        Button("Stop") { byMeaning = false }
                    }
                } else if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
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
                                    thumbnail(item)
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
                guard importing == nil, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                if writable, urls.allSatisfy({ (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) {
                    addFiles(urls)
                    return true
                }
                guard urls.count == 1, let root = urls.first,
                      (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
                open(urls)
                return true
            }
            .alert("New Folder", isPresented: $naming) {
                TextField("Folder Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    change(.create(newName, collection))
                }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .searchable(text: $search)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: Binding(get: { !renameItems.isEmpty }, set: { if !$0 { renameItems = [] } })) {
                RenameSheet { base in
                    try renameItems.enumerated().map { index, item in
                        try BatchRename.filename(base, file: item.id, index: index, count: renameItems.count)
                    }
                } save: { input in await rename(input) }
            }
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
                selected = []
                searching = true
                results = []
                progressLabel = ""
                defer { if input == request { searching = false; progressLabel = "" } }
                if !input.search.isEmpty { try? await Task.sleep(for: .milliseconds(240)) }
                guard !Task.isCancelled else { return }
                let snapshot = items
                let scope = snapshot.filter { item in input.collection.map { path in item.folders.contains { $0 == path || $0.hasPrefix(path + "/") } } ?? true }
                let phrase = input.search.trimmingCharacters(in: .whitespacesAndNewlines)
                let initial = Task.detached(priority: .userInitiated) {
                    try ReferenceItem.matches(scope, query: phrase, byMeaning: false)
                }
                let direct = try? await withTaskCancellationHandler { try await initial.value } onCancel: { initial.cancel() }
                guard !Task.isCancelled, input == request else { return }
                results = direct ?? []
                guard input.meaning, !phrase.isEmpty, let folder else { return }
                let access = folder.startAccessingSecurityScopedResource()
                defer { if access { folder.stopAccessingSecurityScopedResource() } }
                let known = Set(results.map(\.id))
                let lookup = Dictionary(scope.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                guard let terms = try? await analyzer.terms(for: scope, root: folder, progress: { done, total, hits in
                    guard input == request, !Task.isCancelled else { return }
                    progressLabel = AppLanguage.text("Search by Meaning") + " · \(done)/\(total)"
                    results += hits.filter { !known.contains($0) }.compactMap { lookup[$0] }
                }, query: phrase), !Task.isCancelled, input == request else { return }
                let work = Task.detached(priority: .userInitiated) {
                    try ReferenceItem.matches(scope, query: phrase, byMeaning: true, imageTerms: terms, limit: input.limit)
                }
                let matches = try? await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled && request == input, let matches { results = matches }
            }
            .onChange(of: readFinderTags) { _, _ in refresh = UUID() }
            .task(id: refresh) {
                guard let folder else { return }
                status = "Reading folder…"
                do {
                    let includeTags = readFinderTags
                    let scan = Task.detached(priority: .userInitiated) {
                        try ReferenceItem.inventory(folder, readFinderTags: includeTags)
                    }
                    let result = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                    guard !Task.isCancelled, folder == self.folder else { return }
                    analyzer = ReferenceSearch()
                    items = result.items
                    folders = result.folders
                    writable = result.acceptsChanges
                    if let collection, !folders.contains(collection) { self.collection = nil }
                    scanID = UUID()
                    status = copyMessage.isEmpty ? "\(items.count) items" : copyMessage
                    copyMessage = ""
                } catch {
                    guard !Task.isCancelled, self.folder == folder else { return }
                    items = []
                    folders = []
                    collection = nil
                    writable = false
                    selecting = false
                    scanID = UUID()
                    status = error.localizedDescription
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 480)
        #endif
    }
}
