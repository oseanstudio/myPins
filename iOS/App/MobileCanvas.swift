// SPDX-License-Identifier: AGPL-3.0-or-later
import MyPinsCore
import SwiftUI

struct MobileCanvas: View {
    @ObservedObject var store: ClipStore
    @State private var board = PinBoard()
    @GestureState private var drag = CGSize.zero
    @GestureState private var pinch: MagnifyGesture.Value?

    private var ids: [UUID] { store.clips.map(\.id) }

    var body: some View {
        GeometryReader { space in
            let view = viewport(space.size)
            ZStack(alignment: .topLeading) {
                Color(uiColor: .secondarySystemBackground)
                ForEach(store.clips) { clip in
                    if let placement = view.placements[clip.id],
                       visible(placement, in: view, size: space.size) {
                        NavigationLink(value: clip.id) {
                            VStack(spacing: 0) {
                                PinThumbnail(store: store, clip: clip)
                                Text(clip.displayTitle).font(.callout).lineLimit(1)
                                    .padding(.horizontal, 8).frame(height: 32)
                            }
                            .frame(width: PinBoard.card.width, height: PinBoard.card.height)
                            .background(.background, in: .rect(cornerRadius: 12))
                            .clipShape(.rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .scaleEffect(placement.scale * view.zoom)
                        .rotationEffect(.radians(placement.angle))
                        .position(view.screen(placement.center))
                    }
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture().updating($drag) { value, state, _ in
                state = value.translation
            }.onEnded { value in
                board.origin.x += value.translation.width
                board.origin.y += value.translation.height
            })
            .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in
                state = value
            }.onEnded { value in
                board.zoom(by: value.magnification, at: anchor(value, space.size))
            })
            .overlay(alignment: .bottomTrailing) {
                Button("Frame All", systemImage: "arrow.up.left.and.arrow.down.right") {
                    fit(space.size)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding()
            }
            .overlay(alignment: .top) {
                if let error = store.boardError { Text(error).font(.caption).padding().background(.bar) }
            }
            .onChange(of: space.size, initial: true) { _, size in fit(size) }
            .onChange(of: store.board) { _, _ in fit(space.size) }
            .onChange(of: ids) { _, _ in fit(space.size) }
        }
    }

    private func visible(_ item: PinBoard.Placement, in view: PinBoard, size: CGSize) -> Bool {
        let rect = item.bounds
        return CGRect(origin: view.screen(rect.origin),
                      size: CGSize(width: rect.width * view.zoom, height: rect.height * view.zoom))
            .intersects(CGRect(origin: .zero, size: size))
    }

    private func fit(_ size: CGSize) {
        board = store.board
        board.arrangeNew(ids)
        board.frame(Set(ids), in: size)
    }

    private func anchor(_ value: MagnifyGesture.Value, _ size: CGSize) -> CGPoint {
        CGPoint(x: size.width * value.startAnchor.x, y: size.height * value.startAnchor.y)
    }

    private func viewport(_ size: CGSize) -> PinBoard {
        var result = board
        if let pinch { result.zoom(by: pinch.magnification, at: anchor(pinch, size)) }
        result.origin.x += drag.width
        result.origin.y += drag.height
        return result
    }
}
