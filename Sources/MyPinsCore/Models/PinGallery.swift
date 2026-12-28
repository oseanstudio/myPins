// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
#if os(macOS)
import AppKit
import CoreTransferable
#endif
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import QuickLookThumbnailing
import QuickLook

#if os(macOS)
struct GalleryDragFile: Sendable {
    let filename: String
    let type: UTType
    let write: @MainActor @Sendable () async throws -> URL
}

struct GalleryDragItem: Transferable, Identifiable {
    let id: UUID
    let file: GalleryDragFile?

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { CollectionDrag.pin($0.id) })
            .visibility(.ownProcess)
        FileRepresentation(exportedContentType: .data) { item in
            guard let file = item.file else { throw CocoaError(.fileNoSuchFile) }
            return SentTransferredFile(try await file.write())
        }
        .exportingCondition { $0.file != nil }
    }
}
#endif

private struct PinPreview: ViewModifier {
    @ObservedObject var store: ClipStore
    @Binding var requested: UUID?
    @State private var files = [URL]()
    @State private var file: URL?
    @State private var text: Clip?

    func body(content: Content) -> some View {
        content
            .quickLookPreview($file, in: files)
            .sheet(item: $text) { clip in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(clip.displayTitle).font(.title2.bold())
                            if !clip.postText.isEmpty { Text(clip.postText) }
                            if !clip.notes.isEmpty && clip.notes != clip.postText { Text(clip.notes) }
                            if clip.url != Clip.clipboardTextURL { Text(clip.url).foregroundStyle(.secondary) }
                        }.textSelection(.enabled).padding().frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toolbar {
                        Button("Done") { text = nil }.keyboardShortcut(.cancelAction)
                    }
                }
                #if os(macOS)
                .frame(minWidth: 420, idealWidth: 560, minHeight: 300, idealHeight: 520)
                #endif
            }
            .task(id: requested) {
                guard let id = requested else { return }
                defer { if requested == id && !Task.isCancelled { requested = nil } }
                guard let pin = store.clips.first(where: { $0.id == id }), store.isUnlocked else { return }
                if pin.media.isEmpty { text = pin; return }
                var urls = [URL]()
                for attachment in pin.media {
                    guard !Task.isCancelled, store.isUnlocked, requested == id else { return }
                    if let url = await store.decryptedMediaTempURL(for: attachment), !urls.contains(url) {
                        urls.append(url)
                    }
                }
                guard !Task.isCancelled, store.isUnlocked, requested == id else { return }
                files = urls
                file = urls.first
                if urls.isEmpty { store.lastError = "This attachment is unavailable for Quick Look." }
            }
            .onChange(of: store.isUnlocked) { _, unlocked in
                if !unlocked { requested = nil; text = nil; file = nil; files = [] }
            }
            .onDisappear { requested = nil }
    }
}

public extension View {
    func pinPreview(_ requested: Binding<UUID?>, store: ClipStore) -> some View {
        modifier(PinPreview(store: store, requested: requested))
    }
}

public struct PinThumbnail: View {
    let store: ClipStore
    let clip: Clip
    let report: (CGFloat) -> Void
    @AppStorage("linkAppearance") private var style = LinkAppearance.snapshot
    @AppStorage("linkSiteBadge") private var siteBadge = false
    @AppStorage("galleryCaptions") private var showsCaptions = true
    private var showLinkOverlay: Bool {
        #if os(iOS)
        return false // Source information has its own row on touch devices.
        #else
        return true
        #endif
    }
    @AppStorage("rawDevelop") private var develop = false
    @State private var image: CGImage?
    #if os(iOS)
    @State private var excerpt: String?
    @ViewBuilder private var mobilePlaceholder: some View {
        let file = clip.media.first
        let title = excerpt ?? PreviewContent.title(clip)
        let site = clip.previewAddress != nil
        VStack(alignment: .leading, spacing: 6) {
            if !site, let file, excerpt == nil {
                HStack {
                    Image(systemName: file.kind == .audio ? "waveform" : file.isPDF ? "doc.richtext" : "doc")
                    Text(Int64(file.byteSize), format: .byteCount(style: .file))
                        .font(.caption2).lineLimit(1)
                }.foregroundStyle(.secondary)
            }
            Text(verbatim: title).font(.subheadline.weight(site ? .semibold : .regular))
                .lineLimit(5).minimumScaleFactor(0.82).multilineTextAlignment(.leading)
            if site, !clip.postText.isEmpty && clip.postText != title {
                Text(clip.postText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(11)
    }
    #endif
    @AppStorage("autoLinkSnapshots") private var automatic = false
    @State private var revision = 0

    public init(store: ClipStore, clip: Clip, report: @escaping (CGFloat) -> Void = { _ in }) {
        self.store = store
        self.clip = clip
        self.report = report
    }

    private var cover: ArchivedMedia? {
        clip.cardMedia(default: style)
    }

    public var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            #if os(iOS)
            Color.clear.overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    mobilePlaceholder
                }
            }
            #else
            if let image, let cover {
                let snapshot = cover.id == clip.savedSnapshot?.id
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: snapshot ? .fill : .fit)
            } else if let site = clip.siteName {
                VStack(spacing: 6) {
                    Text(clip.displayTitle).font(.callout.weight(.medium)).lineLimit(3)
                    Text(site).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.multilineTextAlignment(.center).padding(10)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: clip.hasVideo ? "play.rectangle" : clip.media.isEmpty ? "text.alignleft" : "doc")
                    Text(clip.postText.isEmpty ? clip.displayTitle : clip.postText)
                        .lineLimit(4).multilineTextAlignment(.center)
                }
                .font(.caption).foregroundStyle(.secondary).padding(6)
            }
            #endif
        }
        .clipped()
        .overlay(alignment: .bottomLeading) {
            if showLinkOverlay, let site = clip.siteName, image != nil, cover != nil {
                GeometryReader { proxy in
                    Text(siteBadge ? site : clip.displayTitle)
                        .font(.caption.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.black.opacity(0.72), in: Capsule())
                        .frame(maxWidth: proxy.size.width * 0.85, alignment: .leading)
                        .padding(7).frame(maxHeight: .infinity, alignment: .bottom)
                }.allowsHitTesting(false)
            }
        }
        .task(id: automatic && WebSnapshot.eligible(clip, style: style) ? SnapshotQueue.Job(clip) : nil) {
            guard automatic, WebSnapshot.eligible(clip, style: style) else { return }
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            store.scheduleSnapshot(clip)
        }
        .onReceive(store.thumbnailRefresh) { id in if id == clip.id { revision += 1 } }
        .task(id: (cover?.thumbnailID ?? "") + String(revision) + String(develop)) {
            image = nil
            #if os(iOS)
            excerpt = nil
            #endif
            guard let media = cover else { return }
            let full = develop
            let key = (media.thumbnailID + (full && media.kind == .image ? ".developed" : "")) as NSString
            if let cached = store.thumbnailCache.object(forKey: key) {
                image = cached
                report(CGFloat(cached.width) / CGFloat(cached.height))
                return
            }
            for attempt in 0..<4 {
                guard !Task.isCancelled else { return }
                if media.kind != .image || media.isSVG {
                    if var file = await store.decryptedMediaTempURL(for: media) {
                        let preview: CGImage?
                        var video = media.kind == .video
                        #if os(iOS)
                        if media.kind == .document {
                            let sourceURL = file
                            let (detected, text) = await Task.detached(priority: .utility) {
                                guard let handle = try? FileHandle(forReadingFrom: sourceURL) else { return (nil as String?, nil as String?) }
                                defer { try? handle.close() }
                                let bytes = (try? handle.read(upToCount: 65536)) ?? Data()
                                let type = PreviewContent.type(bytes)
                                return (type?.identifier, type == nil ? PreviewContent.excerpt(bytes) : nil)
                            }.value
                            guard !Task.isCancelled, store.isUnlocked else { return }
                            if let detected, let kind = UTType(detected), let ext = kind.preferredFilenameExtension {
                                video = kind.conforms(to: .movie)
                                if file.pathExtension.lowercased() != ext,
                                   let bytes = try? await store.loadDecryptedMediaBytes(for: media),
                                   let typed = store.tempMediaURL(for: bytes, mimeType: kind.preferredMIMEType ?? media.mimeType,
                                                                  cacheKey: media.sha256, filename: "Preview." + ext) {
                                    file = typed
                                }
                            } else if let text {
                                excerpt = text
                                return
                            }
                        }
                        #endif
                        if video {
                            preview = await MovieStill.cover(url: file, seconds: media.coverSeconds == nil ? nil : media.previewTime)
                        } else {
                            let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 720, height: 720), scale: 1, representationTypes: .thumbnail)
                            preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
                        }
                        guard let preview, !Task.isCancelled, store.isUnlocked else { return }
                        store.thumbnailCache.setObject(preview, forKey: key, cost: preview.bytesPerRow * preview.height)
                        image = preview
                        report(CGFloat(preview.width) / CGFloat(preview.height))
                        return
                    }
                } else if let bytes = try? await store.loadDecryptedMediaBytes(for: media) {
                    let preview = await Task.detached(priority: .utility) { () -> CGImage? in
                        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                        return PhotoRaster.render(source, bytes: bytes, size: 720, develop: full)
                    }.value
                    guard !Task.isCancelled, let preview else { return }
                    store.thumbnailCache.setObject(preview, forKey: key, cost: preview.bytesPerRow * preview.height)
                    image = preview
                    report(CGFloat(preview.width) / CGFloat(preview.height))
                    return
                }
                try? await Task.sleep(for: .seconds(1 << attempt))
            }
        }
    }
}

enum GalleryNavigation {
    static func edgeStep(_ y: CGFloat, height: CGFloat) -> CGFloat {
        let edge = min(36, height / 4)
        guard edge > 0 else { return 0 }
        if y < edge { return max(-32, (y - edge) * 0.7) }
        if y > height - edge { return min(32, (y - height + edge) * 0.7) }
        return 0
    }

    static func next(from index: Int?, frames: [CGRect], horizontal: Bool, forward: Bool) -> Int {
        guard let index, frames.indices.contains(index) else { return forward ? 0 : frames.count - 1 }
        let current = frames[index]
        var best = index
        var distance = CGFloat.infinity
        for i in frames.indices where i != index {
            let dx = frames[i].midX - current.midX
            let dy = frames[i].midY - current.midY
            let primary = (horizontal ? dx : dy) * (forward ? 1 : -1)
            guard primary > 0 else { continue }
            let cross = abs(horizontal ? dy : dx)
            let score = primary + cross * 3
            if score < distance { distance = score; best = i }
        }
        return best
    }
}

private struct GalleryScrollingKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    var galleryIsScrolling: Bool {
        get { self[GalleryScrollingKey.self] }
        set { self[GalleryScrollingKey.self] = newValue }
    }
}

private struct GalleryScrolling: ViewModifier {
    @Binding var scrolling: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, iOS 18, *) {
            content.onScrollPhaseChange { _, phase in scrolling = phase.isScrolling }
        } else {
            content
        }
    }
}

public struct PinGallery<Card: View>: View {
    @AppStorage("selectionTint") private var selectionTint = SelectionTint.system
    @ObservedObject var store: ClipStore
    let mode: GalleryViewMode
    let size: Double
    private let navigationAnchor: UUID?
    @AppStorage("rememberGalleryPosition") private var rememberPosition = true
    private let importDrop: (([NSItemProvider], String) -> Bool)?
    let card: (Clip, PinThumbnail) -> Card
    @AppStorage("galleryGap") private var gap = 10.0
    @AppStorage("gallerySurface") private var surface = 0
    @AppStorage("galleryCaptions") private var captions = true
    @FocusState private var galleryFocused: Bool
    #if os(macOS)
    @Namespace private var dragScope
    #endif
    @State private var inspector = false
    @State private var editor = false
    @State private var editField: PinEditor.Field?
    @State private var preview: UUID?
    @State private var hovered: UUID?
    @State private var cursor: UUID?
    @State private var anchor: UUID?
    @State private var scrollSpace = UUID()
    @State private var restored: GalleryScope?
    @State private var ratios: [UUID: CGFloat] = [:]
    @State private var scrolling = false

    public init(store: ClipStore, mode: GalleryViewMode, size: Double, navigationAnchor: UUID? = nil,
                importDrop: (([NSItemProvider], String) -> Bool)? = nil,
                @ViewBuilder card: @escaping (Clip, PinThumbnail) -> Card) {
        self.store = store
        self.mode = mode
        self.size = size
        self.navigationAnchor = navigationAnchor
        self.importDrop = importDrop
        self.card = card
    }

    @ViewBuilder
    private func withBatchDrag(_ gallery: some View) -> some View {
        #if os(macOS)
        if #available(macOS 26, *) {
            gallery
                .dragContainer(for: GalleryDragItem.self, in: dragScope) { (ids: [UUID]) in
                    let requested = Set(ids)
                    return store.clips.filter { requested.contains($0.id) }.map { store.galleryDragItem(for: $0) }
                }
                .dragContainerSelection(Array(store.selection), containerNamespace: dragScope)
        } else {
            gallery
        }
        #else
        gallery
        #endif
    }

    @ViewBuilder
    private func selectionDrag(_ tile: some View, clip: Clip, selected: Bool) -> some View {
        #if os(macOS)
        if #available(macOS 26, *), selected, store.selection.count > 1 {
            tile.draggable(containerItemID: clip.id, containerNamespace: dragScope)
        } else {
            tile.onDrag {
                guard selected, store.selection.count > 1 else {
                    return store.galleryDragProvider(for: clip)
                }
                let provider = NSItemProvider()
                provider.register(CollectionDrag.pins(store.selection))
                return provider
            } preview: {
                Label(selected && store.selection.count > 1 ? "\(store.selection.count) Pins" : clip.displayTitle,
                      systemImage: selected && store.selection.count > 1 ? "square.stack" : "pin")
                    .lineLimit(1)
                    .frame(maxWidth: 150)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        #else
        tile.draggable(selected ? CollectionDrag.pins(store.selection) : CollectionDrag.pin(clip.id)) {
            Label(selected ? "\(store.selection.count) Pins" : clip.displayTitle, systemImage: "square.stack")
                .padding(8).background(.regularMaterial, in: Capsule())
        }
        #endif
    }

    public var body: some View {
        Group {
            if mode.available(for: store.clips.count) == .infinity && !store.selecting {
                EndlessGallery(store: store, size: size, gap: gap, card: card, hovered: $hovered)
            } else { withBatchDrag(standard) }
        }
        .pinPreview($preview, store: store)
        .background {
            if let target = store.selecting ? (cursor.flatMap { store.selection.contains($0) ? $0 : nil } ?? store.selection.first) : hovered {
                Button("Quick Look") { preview = target }
                    .keyboardShortcut(.space, modifiers: [])
                    .frame(width: 0, height: 0).clipped().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .onChange(of: store.galleryScope) { _, _ in hovered = nil }
        .onChange(of: store.selecting) { _, selecting in
            if selecting { galleryFocused = true }
            else { anchor = nil; cursor = nil }
        }
        .sheet(isPresented: $editor) {
            PinEditor(store: store, pins: store.clips.filter { store.selection.contains($0.id) }, focus: editField)
        }
        .sheet(isPresented: $inspector) { SelectionInfo(store: store) }
        .background(surface == 1 ? Color.white : surface == 2 ? Color(white: 0.09) : Color.clear)
        .transformEnvironment(\.colorScheme) { scheme in
            if surface != 0 { scheme = surface == 1 ? .light : .dark }
        }
    }

    @AppStorage("galleryKeys") private var mapping = GalleryAction.defaults
    @State private var refresh = UUID()

    private func perform(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty, let index = GalleryAction.bindings(mapping).firstIndex(of: press.key.character)
        else { return .ignored }
        let action = GalleryAction.allCases[index]
        if action == .inspect { inspector = true; return .handled }
        let selected = store.clips.filter { store.selection.contains($0.id) }
        guard store.selecting, let first = selected.first, store.selectedFilter != .trash else { return .ignored }
        switch action {
        case .inspect, .collection: inspector = true
        case .author: editField = .author; editor = true
        case .tags: editField = .tags; editor = true
        case .notes where selected.count == 1: editField = .notes; editor = true
        case .link where selected.count == 1: editField = .url; editor = true
        case .favorite:
            let favorite = !selected.allSatisfy(\.isFavorite)
            Task { _ = await store.batch(selected.map(\.id)) { _, pin in pin.isFavorite = favorite } }
        case .copy:
            let text = selected.map { "mypins://item/" + $0.id.uuidString }.joined(separator: "\n")
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
        case .similar where first.visual != nil: store.rankSimilar(to: first)
        case .analyze where selected.count == 1: Task { await store.analyzeImage(first) }
        case .navigate where !first.paths.isEmpty:
            Task { await store.showInCollection(first) }
        case .thumbnail:
            for pin in selected {
                for media in pin.media { store.evictThumbnail(media) }
            }
            refresh = UUID()
        default: return .ignored
        }
        return .handled
    }

    private var standard: some View {
        GeometryReader { proxy in
            let clips = store.clips
            let scope = store.galleryScope
            let engine = GalleryLayoutEngine(mode: mode == .infinity ? .grid : mode, metrics: .init(
                targetSize: size, spacing: gap, insets: 10, captionHeight: captions ? 36 : 0, listRowHeight: 72))
            let adaptive = mode == .masonry || mode == .justified
            #if os(iOS)
            let sizes = adaptive ? clips.map { ratios[$0.id] ?? $0.cardRatio(nil) } : Array(repeating: CGFloat(1), count: clips.count)
            let footers = mode == .masonry ? clips.map { $0.previewAddress == nil ? CGFloat.zero : 30 } : []
            let frames = engine.layout(aspectRatios: sizes, width: proxy.size.width, footerHeights: footers).frames
            #else
            let sizes = adaptive ? clips.map { $0.cardRatio(ratios[$0.id]) } : Array(repeating: CGFloat(1), count: clips.count)
            let frames = engine.layout(aspectRatios: sizes, width: proxy.size.width).frames
            #endif
            let columns = mode == .masonry
            let groups = Dictionary(grouping: frames.indices) { columns ? frames[$0].minX : frames[$0].minY }
            let keys = groups.keys.sorted()
            ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id(scrollSpace)
                if mode != .list && store.hasGalleryGroups {
                    GalleryGroups(store: store, size: size, spacing: gap, importDrop: importDrop)
                }
                VStack(spacing: 0) {
                if columns {
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(keys, id: \.self) { key in
                            LazyVStack(spacing: gap) {
                                tiles(groups[key] ?? [], clips: clips, frames: frames)
                            }
                            .frame(width: frames.first?.width ?? 0)
                        }
                    }
                    .padding(10)
                } else {
                    LazyVStack(alignment: .leading, spacing: mode == .list ? 0 : gap) {
                        ForEach(keys, id: \.self) { key in
                            HStack(spacing: gap) {
                                tiles(groups[key] ?? [], clips: clips, frames: frames)
                            }
                        }
                    }
                    .padding(10)
                }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(refresh)
                #if os(macOS)
                .modifier(GalleryMarquee(store: store, frames: frames, clips: clips))
                #endif
            }
            .modifier(GalleryScrolling(scrolling: $scrolling))
            .coordinateSpace(name: scrollSpace)
            .onDisappear { scrolling = false }
            .task(id: scope) {
                restored = nil
                cursor = nil
                anchor = nil
                #if os(macOS)
                if let navigationAnchor, clips.contains(where: { $0.id == navigationAnchor }) {
                    galleryFocused = true
                }
                #endif
                if store.collectionReveal == nil {
                    let target = rememberPosition ? store.galleryMemory.anchor(in: scope, pins: clips) : navigationAnchor ?? scrollSpace
                    if let target {
                        await Task.yield()
                        guard !Task.isCancelled, store.galleryScope == scope else { return }
                        proxy.scrollTo(target, anchor: !rememberPosition && navigationAnchor == target ? .center : .top)
                    }
                }
                await Task.yield()
                if !Task.isCancelled { restored = scope }
            }
            .onChange(of: store.collectionReveal, initial: true) { _, id in
                guard let id, clips.contains(where: { $0.id == id }) else { return }
                proxy.scrollTo(id, anchor: .center)
                store.didRevealInCollection(id)
            }
            .onChange(of: rememberPosition) { _, enabled in
                if !enabled { store.galleryMemory.clear() }
            }
            .onPreferenceChange(TopPin.self) { item in
                Task { @MainActor in
                    guard rememberPosition, let item, restored == scope, store.galleryScope == scope else { return }
                    store.galleryMemory.remember(item.id, in: scope)
                }
            }
            .focusable()
            .focused($galleryFocused)
            .onKeyPress(characters: .lowercaseLetters, phases: .down, action: perform)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                if press.modifiers == .option, press.key == .upArrow || press.key == .downArrow,
                   scope.orderScope != nil, store.selecting, store.selection.count == 1,
                   let id = store.selection.first, let index = clips.firstIndex(where: { $0.id == id }) {
                    let adjacent = index + (press.key == .upArrow ? -1 : 1)
                    if clips.indices.contains(adjacent) {
                        Task {
                            if await store.reorderGalleryPin(id, relativeTo: clips[adjacent].id) { proxy.scrollTo(id) }
                        }
                    }
                    return .handled
                }
                guard !clips.isEmpty, press.modifiers.intersection([.command, .option, .control]).isEmpty else {
                    return .ignored
                }
                let from = (cursor ?? navigationAnchor).flatMap { id in clips.firstIndex(where: { $0.id == id }) }
                let horizontal = press.key == .leftArrow || press.key == .rightArrow
                let forward = press.key == .downArrow || press.key == .rightArrow
                let next = GalleryNavigation.next(from: from, frames: frames, horizontal: horizontal, forward: forward)
                guard clips.indices.contains(next) else { return .ignored }
                if !store.selecting { store.selecting = true }
                let target = clips[next].id
                if press.modifiers.contains(.shift), let anchor, let start = clips.firstIndex(where: { $0.id == anchor }) {
                    store.selection = Set(clips[min(start, next)...max(start, next)].map(\.id))
                } else {
                    anchor = target
                    store.selection = [target]
                }
                cursor = target
                proxy.scrollTo(target)
                return .handled
            }
            }
        }
    }

    private func tiles(_ indices: [Int], clips: [Clip], frames: [CGRect]) -> some View {
        ForEach(indices, id: \.self) { index in
            let clip = clips[index]
            let frame = frames[index]
            card(clip, PinThumbnail(store: store, clip: clip) { ratio in
                guard mode == .masonry || mode == .justified else { return }
                if ratios[clip.id] != ratio { ratios[clip.id] = ratio }
            })
            .environment(\.galleryIsScrolling, scrolling)
            .frame(width: max(1, frame.width), height: max(1, frame.height))
            .onHover { inside in
                if inside { hovered = clip.id } else if hovered == clip.id { hovered = nil }
            }
            #if os(macOS)
            .onDrag { store.galleryDragProvider(for: clip) }
            #else
            .draggable(CollectionDrag.pin(clip.id))
            #endif
            .dropDestination(for: CollectionDrag.self) { items, _ in
                guard store.galleryScope.orderScope != nil, items.count == 1,
                      case .pin(let source) = items[0], source != clip.id else { return false }
                Task { _ = await store.reorderGalleryPin(source, relativeTo: clip.id) }
                return true
            }
            .allowsHitTesting(!store.selecting)
            .overlay {
                if store.selecting {
                    let selected = store.selection.contains(clip.id)
                    let tile = Button {
                        cursor = clip.id
                        galleryFocused = true
                        #if os(macOS)
                        if NSEvent.modifierFlags.contains(.shift), let anchor, store.selection.contains(anchor),
                           let start = clips.firstIndex(where: { $0.id == anchor }) {
                            store.selection.formUnion(clips[min(start, index)...max(start, index)].map(\.id))
                            return
                        }
                        #endif
                        if selected {
                            store.selection.remove(clip.id)
                            if anchor == clip.id { anchor = nil }
                        } else {
                            store.selection.insert(clip.id)
                            anchor = clip.id
                        }
                    } label: {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(selected ? selectionTint.color : .clear, lineWidth: 3)
                            .contentShape(Rectangle())
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.title2).foregroundStyle(.white, selectionTint.color)
                                    .background(.black.opacity(0.4), in: Circle()).padding(6)
                            }
                    }.buttonStyle(.plain).accessibilityLabel(clip.displayTitle)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    selectionDrag(tile, clip: clip, selected: selected)
                }
            }
            .background {
                GeometryReader { tile in
                    let rect = tile.frame(in: .named(scrollSpace))
                    Color.clear.preference(key: TopPin.self, value: rect.maxY > 1 ?
                        VisibleAnchor(id: clip.id, y: max(0, rect.minY), x: rect.minX) : nil)
                }
            }
            .id(clip.id)
        }
    }
}

#if os(macOS)
private final class MarqueeSurface: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func followPointer() -> CGPoint? {
        guard let window, let scroll = enclosingScrollView, let document = scroll.documentView,
              NSEvent.pressedMouseButtons & 1 == 1 else { return nil }
        let position = window.mouseLocationOutsideOfEventStream
        let clip = scroll.contentView
        let cursor = clip.convert(position, from: nil)
        let bounds = clip.bounds
        let delta = GalleryNavigation.edgeStep(cursor.y - bounds.minY, height: bounds.height)
        if delta != 0 {
            var next = bounds
            next.origin.y += delta
            clip.scroll(to: clip.constrainBoundsRect(next).origin)
            scroll.reflectScrolledClipView(clip)
        }
        guard document.window === window else { return nil }
        return convert(position, from: nil)
    }
}

private struct MarqueeBackground: NSViewRepresentable {
    let surface: MarqueeSurface
    func makeNSView(context: Context) -> MarqueeSurface { surface }
    func updateNSView(_ nsView: MarqueeSurface, context: Context) {}
}

private struct GalleryMarquee: ViewModifier {
    @AppStorage("selectionTint") private var selectionTint = SelectionTint.system
    @ObservedObject var store: ClipStore
    let frames: [CGRect]
    let clips: [Clip]
    @State private var initial: Set<UUID>?
    @State private var surface = MarqueeSurface(frame: .zero)
    @GestureState private var start: CGPoint?
    @State private var area: CGRect?

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .background(MarqueeBackground(surface: surface))
            .overlay(alignment: .topLeading) {
                if let area {
                    Rectangle().fill(selectionTint.color.opacity(0.14))
                        .overlay(Rectangle().stroke(selectionTint.color))
                        .frame(width: area.width, height: area.height)
                        .offset(x: area.minX, y: area.minY)
                        .allowsHitTesting(false)
                }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 5)
                .updating($start) { drag, state, _ in
                    guard store.selecting, state == nil else { return }
                    if let hit = frames.firstIndex(where: { $0.contains(drag.startLocation) }),
                       clips.indices.contains(hit), store.selection.contains(clips[hit].id) { return }
                    state = drag.startLocation
                }
            )
            .task(id: start) {
                guard let start else { area = nil; return }
                while !Task.isCancelled, store.selecting, let point = surface.followPointer() {
                    let rect = CGRect(x: start.x, y: start.y, width: point.x - start.x,
                                      height: point.y - start.y).standardized
                    if rect != area { area = rect }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                if !Task.isCancelled { area = nil }
            }
            .onChange(of: area) { _, rect in
                guard let rect, store.selecting else { initial = nil; return }
                if initial == nil {
                    initial = NSEvent.modifierFlags.intersection([.shift,.command]).isEmpty ? [] : store.selection
                }
                var matched = initial ?? []
                for i in frames.indices where clips.indices.contains(i) && rect.intersects(frames[i]) {
                    matched.insert(clips[i].id)
                }
                if store.selection != matched { store.selection = matched }
            }
    }
}
#endif

enum CaptionDetail: String, CaseIterable {
    case none = "Title Only", dimensions = "Dimensions", size = "File Type and Size", source = "Source", tags = "Tags", filename = "Filename"
    func text(for pin: Clip) -> String? {
        switch self {
        case .none: return nil
        case .dimensions:
            guard let info = pin.visual, info.width > 0, info.height > 0 else { return nil }
            return "\(info.width) × \(info.height)"
        case .size:
            guard let file = pin.media.first else { return nil }
            let kind = pin.media.count == 1 ? String(file.mimeType.split(separator: "/").last ?? "").uppercased() : "\(pin.media.count) files"
            return kind + " · " + ByteCountFormatter.string(fromByteCount: Int64(pin.bytes), countStyle: .file)
        case .source:
            if let source = PinSource.identify(pin) { return source.rawValue }
            guard let host = URL(string: pin.url)?.host, host != "clipboard.local" else { return nil }
            return host
        case .tags: return pin.tags.isEmpty ? nil : pin.tags.joined(separator: " · ")
        case .filename: return pin.media.first?.filename
        }
    }
}

public struct PinCaption: View {
    let clip: Clip
    @AppStorage("galleryDetail") private var detail: CaptionDetail = .none

    public init(_ clip: Clip) { self.clip = clip }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(iOS)
            Text(PreviewContent.title(clip)).font(.subheadline.weight(.medium))
            #else
            Text(clip.displayTitle).font(.callout)
            #endif
            if let value = detail.text(for: clip) {
                Text(value).font(.caption2).foregroundStyle(.secondary)
            }
        }.lineLimit(1).allowsTightening(true)
    }
}

public struct GalleryControls: View {
    let store: ClipStore
    @State private var snapshotSettings = false
    @Binding var mode: GalleryViewMode
    @Binding var size: Double
    let count: Int
    private var displayed: GalleryViewMode { mode.available(for: count) }

    public init(store: ClipStore, mode: Binding<GalleryViewMode>, size: Binding<Double>, count: Int) {
        self.store = store
        self.count = count
        _mode = mode
        _size = size
    }

    public var body: some View {
        HStack(spacing: 12) {
            Menu {
                Button("Reshuffle", systemImage: "shuffle") { store.shuffleView() }.disabled(count < 2)
                if store.isShuffled {
                    Button("Reset Shuffle", systemImage: "arrow.uturn.backward") { store.resetShuffle() }
                }
                Picker("Layout", selection: Binding(get: { displayed }, set: { mode = $0 })) {
                    ForEach(GalleryViewMode.allCases.filter { $0.available(for: count) == $0 }, id: \.self) { item in
                        Label(LocalizedStringKey(item.localizedName), systemImage: item.systemImage).tag(item)
                    }
                }
                Divider()
                #if os(macOS)
                PlaybackOptions()
                #endif
                Menu("Settings", systemImage: "gearshape") {
                    MediaAppearance()
                    LinkAppearancePicker(settings: $snapshotSettings)
                    GalleryOptions().pickerStyle(.menu)
                }
            } label: {
                Label(LocalizedStringKey(displayed.localizedName), systemImage: displayed.systemImage).fixedSize()
            }
            .fixedSize()
            Spacer()
            if mode != .list {
                Image(systemName: "square.grid.3x3").foregroundStyle(.secondary)
                Slider(value: $size, in: 100...340, step: 10)
                    .frame(maxWidth: 150).accessibilityLabel("Thumbnail size")
                Image(systemName: "square").foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $snapshotSettings) {
            SnapshotSettings(queue: store.snapshots, store: store).defaultAppStorage(store.appearance)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}
