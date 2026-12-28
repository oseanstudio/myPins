// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import ImageIO
import MyPinsCore
import SwiftUI

struct PinCanvasView: View {
    @ObservedObject var store: ClipStore
    let open: (Clip) -> Void
    @State private var canvas = CanvasSession()
    @State private var preview: UUID?
    @State private var showControls = false

    var body: some View {
        let cards = store.canvasItems
        VStack(spacing: 0) {
            GeometryReader { space in
                ZStack(alignment: .topLeading) {
                    Color(nsColor: .underPageBackgroundColor)
                    dotGrid
                    ForEach(cards) { card in
                        if let item = canvas.board.placements[card.id],
                           canvas.isVisible(item, in: space.size) {
                            let point = canvas.board.screen(item.center)
                            CanvasCard(store: store, clip: card.pin, selected: canvas.selection.contains(card.id),
                                       zoom: item.scale * canvas.board.zoom)
                                .rotationEffect(.radians(Double(item.angle)))
                                .position(point)
                        }
                    }
                    if let copy = canvas.transientCopy,
                       let pin = cards.first(where: { $0.id == copy.source })?.pin,
                       let placement = canvas.board.placements[copy.id] {
                        CanvasCard(store: store, clip: pin, selected: true,
                                   zoom: placement.scale * canvas.board.zoom)
                            .rotationEffect(.radians(placement.angle))
                            .position(canvas.board.screen(placement.center))
                    }
                    CanvasInk(board: canvas.board, strokes: store.ink)
                    CanvasInput(session: canvas, preview: { id in
                        preview = cards.first(where: { $0.id == id })?.pin.id
                    }) { id in
                        if let item = cards.first(where: { $0.id == id }) { open(item.pin) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if store.clips.isEmpty && store.ink.isEmpty {
                        ContentUnavailableView("No pins in this view", systemImage: "square.grid.2x2",
                                               description: Text("Try another filter or save a pin."))
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .pinPreview($preview, store: store)
                .onChange(of: space.size, initial: true) { _, size in canvas.size = size }
                .onChange(of: cards.map(\.id), initial: true) { _, ids in
                    canvas.load(ids, store: store)
                }
                .onChange(of: store.ink.isEmpty) { wasEmpty, empty in
                    if wasEmpty && !empty && store.clips.isEmpty { canvas.frameAll() }
                }
                .onChange(of: store.board) { _, board in canvas.receive(board) }
                .overlay(alignment: .top) {
                    if let error = store.inkError ?? store.boardError { Text(error).padding(8).background(.bar) }
                }
                .onChange(of: store.selectedFolder) { _, _ in canvas.frameOnNextChange = true }
                .onChange(of: store.selectedFilter) { _, _ in canvas.frameOnNextChange = true }
                .onChange(of: store.searchQuery) { _, _ in canvas.frameOnNextChange = true }
            }
            Divider()
            HStack(spacing: 10) {
                if let operation = canvas.operation {
                    Text(operation.rawValue + "   ·   Click to apply   ·   Esc to cancel")
                } else if !canvas.selection.isEmpty {
                    Text("\(canvas.selection.count) selected")
                    if canvas.selection.count > 1 {
                        Menu("Arrange Selection", systemImage: "rectangle.3.group") {
                            Button("Group Pins", systemImage: "square.stack.3d.up") { canvas.editGroups(joining: true) }
                            if canvas.selection.contains(where: { canvas.board.placements[$0]?.group != nil }) {
                                Button("Ungroup Pins", systemImage: "square.stack.3d.down.right") { canvas.editGroups(joining: false) }
                            }
                            Divider()
                            ForEach(PinBoard.Arrangement.allCases, id: \.self) { layout in
                                Button(layout.rawValue) { canvas.arrange(layout) }
                            }
                        }.help("Arrange Selection")
                    }
                    if canvas.selection.count == 1, let id = canvas.selection.first {
                        Menu("Canvas Item", systemImage: "ellipsis.circle") {
                            Button("Duplicate on Canvas", systemImage: "plus.square.on.square") {
                                if let copy = store.duplicateOnCanvas(id, layout: canvas.board) {
                                    canvas.load(store.canvasItems.map(\.id), store: store)
                                    canvas.selection = [copy]
                                }
                            }
                            if store.isCanvasDuplicate(id) {
                                Button("Remove Canvas Copy", systemImage: "minus.square", role: .destructive) {
                                    store.removeCanvasDuplicate(id)
                                }
                            }
                        }
                    }
                    FolderButton(folders: store.folders, current: selectedFolder, compact: true) { name in
                        let selected = store.clips.filter { canvas.selection.contains($0.id) }
                        Task {
                            for clip in selected { await store.moveClip(clip, toFolder: name) }
                        }
                    }
                } else {
                    Text("Drag to arrange · Double-click to open")
                }
                Spacer()
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { canvas.zoom(0.8) }
                Button("\(Int((canvas.board.zoom * 100).rounded()))%") { canvas.zoom(1 / canvas.board.zoom) }
                    .labelStyle(.titleOnly)
                    .monospacedDigit()
                    .help("Actual Size")
                Button("Zoom In", systemImage: "plus.magnifyingglass") { canvas.zoom(1.25) }
                Button("Frame All", systemImage: "arrow.up.left.and.arrow.down.right") { canvas.frameAll() }
                    .help("Frame All (Home)")
                Button("Canvas Controls", systemImage: "keyboard") { showControls.toggle() }
                    .help("Canvas Controls")
                    .popover(isPresented: $showControls) {
                        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                            ForEach(CanvasSession.actions.indices, id: \.self) { index in
                                GridRow {
                                    Picker(CanvasSession.actions[index], selection: Binding(
                                        get: { canvas.bindings[index] },
                                        set: { canvas.bind($0, to: index) }
                                    )) {
                                        ForEach(CanvasSession.allowed, id: \.self) { Text($0.uppercased()).tag($0) }
                                    }.labelsHidden().frame(width: 75)
                                    Text(CanvasSession.actions[index])
                                }
                            }
                            Button("Restore Defaults") { canvas.restoreBindings() }
                                .disabled(canvas.bindings == CanvasSession.defaults)
                            Divider()
                            ForEach(CanvasSession.shortcuts, id: \.self) { shortcut in
                                GridRow {
                                    Text(shortcut[0]).font(.callout.monospaced().weight(.medium))
                                    Text(shortcut[1]).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.automatic)
                        .padding(18)
                    }
            }
            .font(.caption)
            .lineLimit(1)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(.bar)
        }
        .onDisappear { canvas.finish(cancel: true) }
    }

    private var selectedFolder: String? {
        let pins = store.clips.filter { canvas.selection.contains($0.id) }
        guard let folder = pins.first?.folder, pins.allSatisfy({ $0.folder == folder }) else { return nil }
        return folder
    }

    private var dotGrid: some View {
        let board = canvas.board
        return Canvas { context, size in
            let step: CGFloat = 28 * pow(2, log2(board.zoom).truncatingRemainder(dividingBy: 1))
            var dots = Path()
            for x in stride(from: board.origin.x.truncatingRemainder(dividingBy: step), to: size.width, by: step) {
                for y in stride(from: board.origin.y.truncatingRemainder(dividingBy: step), to: size.height, by: step) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color(.secondary.opacity(0.35)))
        }
    }
}

private struct CanvasCard: View {
    let store: ClipStore
    let clip: Clip
    let selected: Bool
    let zoom: CGFloat
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: clip.hasVideo ? "play.rectangle" : (clip.media.isEmpty ? "pin" : "doc"))
                        .foregroundStyle(.secondary)
                    Text(clip.postText.isEmpty ? clip.notes : clip.postText)
                        .font(.callout).lineLimit(5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(6)
            }
            Text(clip.displayTitle).font(.caption.weight(.medium)).lineLimit(1)
        }
        .padding(8)
        .frame(width: PinBoard.card.width, height: PinBoard.card.height)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 3 : 1)
        }
        .scaleEffect(zoom)
        .task(id: clip.media.first(where: { $0.kind == .image })?.sha256) {
            image = nil
            guard let media = clip.media.first(where: { $0.kind == .image }),
                  let bytes = try? await store.loadDecryptedMediaBytes(for: media), !Task.isCancelled else { return }
            let thumbnail = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil as CGImage? }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 768
                ] as CFDictionary)
            }.value
            if let thumbnail, !Task.isCancelled { image = NSImage(cgImage: thumbnail, size: .zero) }
        }
    }
}
