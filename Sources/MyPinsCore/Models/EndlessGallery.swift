// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension GalleryViewMode {
    func available(for count: Int) -> GalleryViewMode {
        self == .infinity && count < 2 ? .grid : self
    }
}

struct EndlessTile: Identifiable {
    struct Position: Hashable { let x, y: Int }
    let id: Position
    let index: Int
    let center: CGPoint

    static func visible(in viewport: CGSize, offset: CGSize, pitch: CGFloat, count: Int) -> [Self] {
        guard count > 0, pitch >= 40, pitch.isFinite,
              viewport.width > 0, viewport.height > 0, viewport.width.isFinite, viewport.height.isFinite,
              offset.width.isFinite, offset.height.isFinite else { return [] }
        let stride = count == 2 ? 1 : max(1, Int(ceil(sqrt(Double(count)))))
        let x0 = Int(floor(-offset.width / pitch)), y0 = Int(floor(-offset.height / pitch))
        let x1 = Int(ceil((viewport.width - offset.width) / pitch))
        let y1 = Int(ceil((viewport.height - offset.height) / pitch))
        var result: [Self] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                let index = ((x + y * stride) % count + count) % count
                result.append(Self(id: Position(x: x, y: y), index: index,
                    center: CGPoint(x: (CGFloat(x) + 0.5) * pitch + offset.width,
                                    y: (CGFloat(y) + 0.5) * pitch + offset.height)))
            }
        }
        return result
    }
}

struct EndlessGallery<Card: View>: View {
    @ObservedObject var store: ClipStore
    let size: Double
    let gap: Double
    let card: (Clip, PinThumbnail) -> Card
    @Binding var hovered: UUID?
    @State private var pan = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @State private var scale = 1.0
    @GestureState private var pinch = 1.0

    var body: some View {
        GeometryReader { geo in
            let side = min(680, max(80, size * scale * pinch))
            let offset = CGSize(width: pan.width + drag.width, height: pan.height + drag.height)
            let clips = store.clips
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(EndlessTile.visible(in: geo.size, offset: offset, pitch: side + gap, count: clips.count)) { tile in
                    let clip = clips[tile.index]
                    card(clip, PinThumbnail(store: store, clip: clip))
                        .frame(width: side, height: side).id(clip.id)
                        .onHover { inside in
                            if inside { hovered = clip.id } else if hovered == clip.id { hovered = nil }
                        }
                        .position(tile.center)
                }
            }
            .contentShape(Rectangle()).clipped()
            .simultaneousGesture(DragGesture(minimumDistance: 7)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    pan.width += value.translation.width
                    pan.height += value.translation.height
                })
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { scale = max(80 / size, min(680 / size, scale * $0.magnification)) })
            .overlay(alignment: .bottomTrailing) {
                Button("Reset view", systemImage: "scope") { pan = .zero; scale = 1 }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).padding()
            }
        }
    }
}
