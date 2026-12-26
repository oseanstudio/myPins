// SPDX-License-Identifier: AGPL-3.0-or-later
import MyPinsCore
import SwiftUI

struct MobileCanvas: View {
    @ObservedObject var store: ClipStore
    @State private var board = PinBoard()
    @State private var drawing = false
    @State private var selected: UUID?
    @State private var fingerPan = false
    @State private var gesture: Stroke?
    @State private var undo: [[Change]] = []
    @State private var redo: [[Change]] = []

    private struct Stroke {
        let initial: PinBoard
        let start: CGPoint
        let id: UUID?
        let tool: PinBoard.DragTool
    }

    private struct Change {
        let id: UUID
        let before: PinBoard.Placement
        let after: PinBoard.Placement
    }

    private var ids: [UUID] { store.canvasItems.map(\.id) }

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .topLeading) {
                Color(uiColor: .secondarySystemBackground)
                ForEach(store.canvasItems) { card in
                    if let item = board.placements[card.id], visible(item, in: space.size) {
                        tile(card, item)
                    }
                }
                if drawing {
                    DrawingLayer(store: store, board: $board) { drawing = false }
                        .frame(width: space.size.width, height: space.size.height)
                } else {
                    CanvasInk(board: board, strokes: store.ink)
                    if let selected, let item = board.placements[selected] {
                        handle("arrow.clockwise", at: point(item, tool: .rotate))
                        handle("arrow.up.left.and.arrow.down.right", at: point(item, tool: .resize))
                    }
                    CanvasTouches(tap: { selected = hit($0) }, begin: begin, drag: drag, finish: finish,
                                  magnify: { board.zoom(by: $0, at: $1) })
                        .frame(width: space.size.width, height: space.size.height)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .clipped()
            .overlay(alignment: .top) {
                if let error = store.inkError ?? store.boardError {
                    Text(error).font(.caption).padding().background(.bar)
                }
            }
            .onChange(of: space.size, initial: true) { _, size in fit(size) }
            .onChange(of: store.board) { _, _ in
                if gesture == nil {
                    let firstLayout = board.placements.isEmpty
                    refresh()
                    if firstLayout { fit(space.size) }
                }
            }
            .onChange(of: store.ink.isEmpty) { wasEmpty, empty in
                if wasEmpty && !empty && ids.isEmpty && !drawing { fit(space.size) }
            }
            .onChange(of: ids) { old, new in
                if let selected, !new.contains(selected) { self.selected = nil }
                let changed = Set(old).symmetricDifference(new)
                if !changed.isEmpty {
                    undo.removeAll()
                    redo.removeAll()
                    if changed.allSatisfy(store.isCanvasDuplicate) { refresh() }
                    else { fit(space.size) }
                }
            }
            .onDisappear { finish(false) }
            .overlay(alignment: .bottom) { if !drawing { controls(space.size) } }
        }
    }

    private func tile(_ card: ClipStore.CanvasItem, _ item: PinBoard.Placement) -> some View {
        let clip = card.pin
        let scale = item.scale * board.zoom
        return VStack(spacing: 0) {
            PinThumbnail(store: store, clip: clip)
            Text(clip.displayTitle).font(.callout).lineLimit(1)
                .padding(.horizontal, 8).frame(height: 32)
        }
        .frame(width: PinBoard.card.width, height: PinBoard.card.height)
        .background(.background)
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            if selected == card.id {
                RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 2 / scale)
            }
        }
        .scaleEffect(scale)
        .rotationEffect(.radians(item.angle))
        .position(board.screen(item.center))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(clip.displayTitle)
        .accessibilityAction { selected = card.id }
    }

    private func controls(_ size: CGSize) -> some View {
        HStack(spacing: 0) {
            Button {
                selected = nil
                drawing = true
            } label: {
                Label("Draw", systemImage: "pencil.tip.crop.circle").frame(width: 44, height: 44)
            }
            Button(LocalizedStringKey(fingerPan ? "Move pins with touch" : "Pan with touch"), systemImage: fingerPan ? "hand.raised.fill" : "hand.draw") {
                fingerPan.toggle()
            }
            .frame(minWidth: 44, minHeight: 44)
            Button("Undo", systemImage: "arrow.uturn.backward") { replay(false) }
                .keyboardShortcut("z", modifiers: .command)
                .frame(minWidth: 44, minHeight: 44).disabled(undo.isEmpty)
            Button("Redo", systemImage: "arrow.uturn.forward") { replay(true) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .frame(minWidth: 44, minHeight: 44).disabled(redo.isEmpty)
            Spacer()
            if selected == nil && ids.count > 1 {
                Menu("Arrange Visible Pins", systemImage: "rectangle.3.group") {
                    Section("Arrange all \(ids.count) filtered pins") {
                        ForEach(PinBoard.Arrangement.allCases, id: \.self) { layout in
                            Button(layout.rawValue) { arrange(layout, size: size) }
                        }
                    }
                }.frame(minWidth: 44, minHeight: 44)
            }
            if let selected, let pinID = store.canvasItems.first(where: { $0.id == selected })?.pin.id {
                Menu("Canvas Item", systemImage: "ellipsis.circle") {
                    Button("Duplicate on Canvas", systemImage: "plus.square.on.square") {
                        if let copy = store.duplicateOnCanvas(selected, layout: board) {
                            refresh()
                            self.selected = copy
                        }
                    }
                    if store.isCanvasDuplicate(selected) {
                        Button("Remove Canvas Copy", systemImage: "minus.square", role: .destructive) {
                            store.removeCanvasDuplicate(selected)
                            self.selected = nil
                        }
                    }
                }.frame(minWidth: 44, minHeight: 44)
                NavigationLink(value: pinID) {
                    Label("Open Pin", systemImage: "arrow.up.forward.square").frame(width: 44, height: 44)
                }
                Button("Frame Pin", systemImage: "scope") { board.frame([selected], in: size) }
                    .keyboardShortcut(".", modifiers: [])
                    .frame(minWidth: 44, minHeight: 44)
            }
            Button("Frame All", systemImage: "arrow.up.left.and.arrow.down.right") { fit(size) }
                .keyboardShortcut("0", modifiers: .command)
                .frame(minWidth: 44, minHeight: 44)
        }
        .disabled(gesture != nil)
        .labelStyle(.iconOnly)
        .font(.title3)
        .padding(.horizontal, 8)
        .background(.bar)
    }

    private func point(_ item: PinBoard.Placement, tool: PinBoard.DragTool) -> CGPoint {
        let center = board.screen(item.center)
        let radius = max(34, item.scale * board.zoom * PinBoard.card.height / 2 + 12)
        let sign: CGFloat = tool == .rotate ? -1 : 1
        return CGPoint(x: center.x - sign * radius * sin(item.angle), y: center.y + sign * radius * cos(item.angle))
    }

    private func handle(_ icon: String, at location: CGPoint) -> some View {
        Image(systemName: icon).font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white).frame(width: 32, height: 32)
            .background(Color.accentColor, in: Circle()).shadow(radius: 2)
            .position(location).accessibilityHidden(true)
    }

    private func hit(_ point: CGPoint) -> UUID? {
        let world = board.world(point)
        return store.canvasItems.reversed().first { board.placements[$0.id]?.contains(world) == true }?.id
    }

    private func begin(_ start: CGPoint, pencil: Bool) {
        var id: UUID?
        var tool = PinBoard.DragTool.move
        if pencil || !fingerPan {
            id = hit(start)
            if let selected, let item = board.placements[selected] {
                for candidate in [PinBoard.DragTool.rotate, .resize] {
                    let handle = point(item, tool: candidate)
                    if hypot(start.x - handle.x, start.y - handle.y) <= 24 {
                        id = selected
                        tool = candidate
                        break
                    }
                }
            }
        }
        if let id { selected = id }
        gesture = Stroke(initial: board, start: start, id: id, tool: tool)
    }

    private func drag(_ end: CGPoint) {
        guard let gesture else { return }
        if let id = gesture.id {
            board = gesture.initial.dragging(id, tool: gesture.tool, from: gesture.start, to: end)
        } else {
            board.origin = CGPoint(x: gesture.initial.origin.x + end.x - gesture.start.x,
                                   y: gesture.initial.origin.y + end.y - gesture.start.y)
        }
    }

    private func finish(_ commit: Bool) {
        guard let stroke = gesture else { return }
        gesture = nil
        let result = board
        if !commit { board = stroke.initial }
        refresh()
        guard commit, let id = stroke.id, ids.contains(id), let before = board.placements[id],
              let after = result.placements[id], before != after else { return }
        undo.append([Change(id: id, before: before, after: after)])
        if undo.count > 50 { undo.removeFirst() }
        redo.removeAll()
        board.placements[id] = after
        store.commitBoard(board, changed: [id])
    }

    private func arrange(_ layout: PinBoard.Arrangement, size: CGSize) {
        guard gesture == nil else { return }
        refresh()
        let old = board
        board.arrange(ids, as: layout)
        let changes = ids.compactMap { id -> Change? in
            guard let before = old.placements[id], let after = board.placements[id], before != after else { return nil }
            return Change(id: id, before: before, after: after)
        }
        guard !changes.isEmpty else { return }
        undo.append(changes)
        if undo.count > 50 { undo.removeFirst() }
        redo.removeAll()
        store.commitBoard(board, changed: Set(changes.map(\.id)))
        board.frame(Set(ids), in: size)
    }

    private func replay(_ forward: Bool) {
        guard let changes = forward ? redo.popLast() : undo.popLast() else { return }
        guard changes.allSatisfy({ board.placements[$0.id] == (forward ? $0.before : $0.after) }) else { return }
        for change in changes { board.placements[change.id] = forward ? change.after : change.before }
        if forward { undo.append(changes) } else { redo.append(changes) }
        selected = changes.count == 1 ? changes.first?.id : nil
        store.commitBoard(board, changed: Set(changes.map(\.id)))
    }

    private func visible(_ item: PinBoard.Placement, in size: CGSize) -> Bool {
        let rect = item.bounds
        return CGRect(origin: board.screen(rect.origin),
                      size: CGSize(width: rect.width * board.zoom, height: rect.height * board.zoom))
            .intersects(CGRect(origin: .zero, size: size))
    }

    private func refresh() {
        board.applyLayout(store.board)
        board.arrangeNew(ids)
    }

    private func fit(_ size: CGSize) {
        gesture = nil
        refresh()
        board.frame(Set(ids), in: CGSize(width: size.width, height: max(0, size.height - 44)), ink: store.ink)
    }
}
