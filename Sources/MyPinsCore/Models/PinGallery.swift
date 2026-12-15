// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import ImageIO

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
        .task(id: clip.media.first(where: { $0.kind == .image })?.sha256) {
            image = nil
            guard let media = clip.media.first(where: { $0.kind == .image }) else { return }
            for attempt in 0..<4 {
                guard !Task.isCancelled else { return }
                if let bytes = try? await store.loadDecryptedMediaBytes(for: media) {
                    let preview = await Task.detached(priority: .utility) { () -> CGImage? in
                        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
                        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 720
                        ] as CFDictionary)
                    }.value
                    guard !Task.isCancelled, let preview else { return }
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
    @State private var ratios: [UUID: CGFloat] = [:]

    public init(store: ClipStore, mode: GalleryViewMode, size: Double,
                @ViewBuilder card: @escaping (Clip, PinThumbnail) -> Card) {
        self.store = store
        self.mode = mode
        self.size = size
        self.card = card
    }

    public var body: some View {
        GeometryReader { proxy in
            let clips = store.clips
            let engine = GalleryLayoutEngine(mode: mode, metrics: .init(
                targetSize: size, spacing: 10, insets: 10, captionHeight: 36, listRowHeight: 72))
            let frames = engine.layout(aspectRatios: clips.map { ratios[$0.id] ?? 1 }, width: proxy.size.width).frames
            let columns = mode == .masonry
            let groups = Dictionary(grouping: frames.indices) { columns ? frames[$0].minX : frames[$0].minY }
            let keys = groups.keys.sorted()
            ScrollView {
                if columns {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(keys, id: \.self) { key in
                            LazyVStack(spacing: 10) {
                                tiles(groups[key] ?? [], clips: clips, frames: frames)
                            }
                            .frame(width: frames.first?.width ?? 0)
                        }
                    }
                    .padding(10)
                } else {
                    LazyVStack(alignment: .leading, spacing: mode == .list ? 0 : 10) {
                        ForEach(keys, id: \.self) { key in
                            HStack(spacing: 10) {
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
            .id(clip.id)
        }
    }
}

public struct GalleryControls: View {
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
