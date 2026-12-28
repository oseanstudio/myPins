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

    static func zoomOffset(_ offset: CGSize, anchor: CGPoint, from: CGFloat, to: CGFloat) -> CGSize {
        guard from > 0, to > 0, from != to else { return offset }
        let factor = to / from
        return CGSize(width: anchor.x + (offset.width - anchor.x) * factor,
                      height: anchor.y + (offset.height - anchor.y) * factor)
    }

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
    @AppStorage("rememberGalleryPosition") private var rememberPosition = true
    @State private var pan = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @State private var scale = 1.0
    @GestureState private var pinch: MagnifyGesture.Value?

    private func remember(in scope: GalleryScope) {
        guard rememberPosition, store.galleryScope == scope else { return }
        store.galleryMemory.rememberInfinity(.init(pan: pan, scale: scale), in: scope)
    }

    var body: some View {
        let scope = store.galleryScope
        GeometryReader { geo in
            let location: (UnitPoint) -> CGPoint = { anchor in
                CGPoint(x: anchor.x * geo.size.width, y: anchor.y * geo.size.height)
            }
            let base = min(680, max(80, size * scale))
            let side = min(680, max(80, base * (pinch?.magnification ?? 1)))
            let origin = EndlessTile.zoomOffset(pan, anchor: location(pinch?.startAnchor ?? .center),
                                                from: base + gap, to: side + gap)
            let offset = CGSize(width: origin.width + drag.width, height: origin.height + drag.height)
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
            .onChange(of: scope, initial: true) { _, scope in
                if !rememberPosition { store.galleryMemory.clear() }
                let viewport = store.galleryMemory.infinityViewport(in: scope)
                pan = viewport.pan
                scale = viewport.scale
            }
            .onChange(of: rememberPosition) { _, enabled in
                if !enabled { store.galleryMemory.clear() }
            }
            .onChange(of: store.collectionReveal, initial: true) { _, id in
                guard let id, let index = clips.firstIndex(where: { $0.id == id }) else { return }
                let columns = clips.count == 2 ? 1 : Int(ceil(sqrt(Double(clips.count))))
                let pitch = min(680, max(80, size * scale)) + gap
                pan = CGSize(width: geo.size.width / 2 - (CGFloat(index % columns) + 0.5) * pitch,
                             height: geo.size.height / 2 - (CGFloat(index / columns) + 0.5) * pitch)
                remember(in: scope)
                store.didRevealInCollection(id)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 7)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    pan.width += value.translation.width
                    pan.height += value.translation.height
                    remember(in: scope)
                })
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value }
                .onEnded { value in
                    let next = min(680, max(80, base * value.magnification))
                    pan = EndlessTile.zoomOffset(pan, anchor: location(value.startAnchor), from: base + gap, to: next + gap)
                    scale = next / max(1, size)
                    remember(in: scope)
                })
            #if os(macOS)
            .overlay {
                GalleryWheel { delta in
                    pan.width += delta.width
                    pan.height += delta.height
                    remember(in: scope)
                }
            }
            #endif
            .overlay(alignment: .bottomTrailing) {
                Button("Reset view", systemImage: "scope") {
                    pan = .zero
                    scale = 1
                    remember(in: scope)
                }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).padding()
            }
        }
    }
}

#if os(macOS)
private struct GalleryWheel: NSViewRepresentable {
    let move: (CGSize) -> Void

    final class Surface: NSView {
        var move: ((CGSize) -> Void)?

        // Let the original SwiftUI cards handle clicks, menus, drags and magnification.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 24
            move?(CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
        }
    }

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ view: Surface, context: Context) { view.move = move }
}
#endif
