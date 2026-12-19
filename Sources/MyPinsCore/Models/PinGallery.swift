// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
#if os(macOS)
import AppKit
#endif
import ImageIO
import AVFoundation
import QuickLookThumbnailing

public struct PinThumbnail: View {
    let store: ClipStore
    let clip: Clip
    let report: (CGFloat) -> Void
    @State private var image: CGImage?

    public init(store: ClipStore, clip: Clip, report: @escaping (CGFloat) -> Void = { _ in }) {
        self.store = store
        self.clip = clip
        self.report = report
    }

    private var cover: ArchivedMedia? {
        clip.media.first(where: { $0.kind == .video && $0.coverSeconds != nil }) ?? clip.media.first(where: { $0.kind == .image }) ?? clip.media.first(where: { $0.kind == .video || $0.kind == .document })
    }

    public var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                VStack(spacing: 6) {
                    Image(systemName: clip.hasVideo ? "play.rectangle" : clip.media.isEmpty ? "text.alignleft" : "doc")
                    Text(clip.postText.isEmpty ? clip.displayTitle : clip.postText)
                        .lineLimit(4).multilineTextAlignment(.center)
                }
                .font(.caption).foregroundStyle(.secondary).padding(6)
            }
        }
        .clipped()
        .task(id: cover?.thumbnailID) {
            image = nil
            guard let media = cover else { return }
            if let cached = store.thumbnailCache.object(forKey: media.thumbnailID as NSString) {
                image = cached
                report(CGFloat(cached.width) / CGFloat(cached.height))
                return
            }
            for attempt in 0..<4 {
                guard !Task.isCancelled else { return }
                if media.kind != .image {
                    if let file = await store.decryptedMediaTempURL(for: media) {
                        let preview: CGImage?
                        if media.kind == .video {
                            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
                            generator.maximumSize = CGSize(width: 720, height: 720)
                            generator.appliesPreferredTrackTransform = true
                            let time = CMTime(seconds: media.previewTime, preferredTimescale: 600)
                            generator.requestedTimeToleranceBefore = .zero
                            generator.requestedTimeToleranceAfter = .zero
                            if let frame = try? await generator.image(at: time) {
                                preview = frame.image
                            } else {
                                generator.requestedTimeToleranceBefore = .positiveInfinity
                                generator.requestedTimeToleranceAfter = .positiveInfinity
                                preview = try? await generator.image(at: .zero).image
                            }
                        } else {
                            let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 720, height: 720), scale: 1, representationTypes: .thumbnail)
                            preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
                        }
                        guard let preview, !Task.isCancelled, store.isUnlocked else { return }
                        store.thumbnailCache.setObject(preview, forKey: media.thumbnailID as NSString, cost: preview.bytesPerRow * preview.height)
                        image = preview
                        report(CGFloat(preview.width) / CGFloat(preview.height))
                        return
                    }
                } else if let bytes = try? await store.loadDecryptedMediaBytes(for: media) {
                    let preview = await Task.detached(priority: .utility) { () -> CGImage? in
                        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 720
                        ] as CFDictionary)
                    }.value
                    guard !Task.isCancelled, let preview else { return }
                    store.thumbnailCache.setObject(preview, forKey: media.thumbnailID as NSString, cost: preview.bytesPerRow * preview.height)
                    image = preview
                    report(CGFloat(preview.width) / CGFloat(preview.height))
                    return
                }
                try? await Task.sleep(for: .seconds(1 << attempt))
            }
        }
    }
}

public struct PinGallery<Card: View>: View {
    @ObservedObject var store: ClipStore
    let mode: GalleryViewMode
    let size: Double
    let card: (Clip, PinThumbnail) -> Card
    @AppStorage("galleryGap") private var gap = 10.0
    @AppStorage("gallerySurface") private var surface = 0
    @AppStorage("galleryCaptions") private var captions = true
    @State private var anchor: UUID?
    @State private var ratios: [UUID: CGFloat] = [:]

    public init(store: ClipStore, mode: GalleryViewMode, size: Double,
                @ViewBuilder card: @escaping (Clip, PinThumbnail) -> Card) {
        self.store = store
        self.mode = mode
        self.size = size
        self.card = card
    }

    public var body: some View {
        Group {
            if mode == .infinity && !store.selecting {
                EndlessGallery(store: store, size: size, gap: gap, card: card)
            } else { standard }
        }
        .onChange(of: store.selecting) { _, _ in anchor = nil }
        .background(surface == 1 ? Color.white : surface == 2 ? Color(white: 0.09) : Color.clear)
        .transformEnvironment(\.colorScheme) { scheme in
            if surface != 0 { scheme = surface == 1 ? .light : .dark }
        }
    }

    private var standard: some View {
        GeometryReader { proxy in
            let clips = store.clips
            let engine = GalleryLayoutEngine(mode: mode == .infinity ? .grid : mode, metrics: .init(
                targetSize: size, spacing: gap, insets: 10, captionHeight: captions ? 36 : 0, listRowHeight: 72))
            let frames = engine.layout(aspectRatios: clips.map { ratios[$0.id] ?? 1 }, width: proxy.size.width).frames
            let columns = mode == .masonry
            let groups = Dictionary(grouping: frames.indices) { columns ? frames[$0].minX : frames[$0].minY }
            let keys = groups.keys.sorted()
            ScrollView {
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
        }
    }

    private func tiles(_ indices: [Int], clips: [Clip], frames: [CGRect]) -> some View {
        ForEach(indices, id: \.self) { index in
            let clip = clips[index]
            let frame = frames[index]
            card(clip, PinThumbnail(store: store, clip: clip) { ratio in
                if ratios[clip.id] != ratio { ratios[clip.id] = ratio }
            })
            .frame(width: max(1, frame.width), height: max(1, frame.height))
            .draggable(CollectionDrag.pin(clip.id))
            .allowsHitTesting(!store.selecting)
            .overlay {
                if store.selecting {
                    let selected = store.selection.contains(clip.id)
                    Button {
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
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                            .contentShape(Rectangle())
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.title2).foregroundStyle(.white, Color.accentColor)
                                    .background(.black.opacity(0.4), in: Circle()).padding(6)
                            }
                    }.buttonStyle(.plain).accessibilityLabel(clip.displayTitle)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .id(clip.id)
        }
    }
}

public struct GalleryControls: View {
    @AppStorage("galleryCaptions") private var captions = true
    @AppStorage("galleryGap") private var gap = 10.0
    @AppStorage("galleryRadius") private var radius = 10.0
    @AppStorage("gallerySurface") private var surface = 0
    @Binding var mode: GalleryViewMode
    @Binding var size: Double
    public init(mode: Binding<GalleryViewMode>, size: Binding<Double>) {
        _mode = mode
        _size = size
    }

    public var body: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("Layout", selection: $mode) {
                    ForEach(GalleryViewMode.allCases, id: \.self) { item in
                        Label(item.localizedName, systemImage: item.systemImage).tag(item)
                    }
                }
                Divider()
                Toggle("Show Captions", isOn: $captions)
                Picker("Spacing", selection: $gap) {
                    ForEach([0.0, 4, 10, 18], id: \.self) { Text("\(Int($0)) pt").tag($0) }
                }.pickerStyle(.menu)
                Picker("Corners", selection: $radius) {
                    ForEach([0.0, 6, 10, 18], id: \.self) { Text("\(Int($0)) pt").tag($0) }
                }.pickerStyle(.menu)
                Picker("Background", selection: $surface) {
                    Text("System").tag(0)
                    Text("Light").tag(1)
                    Text("Dark").tag(2)
                }.pickerStyle(.menu)
            } label: {
                Label(mode.localizedName, systemImage: mode.systemImage).fixedSize()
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
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}
