// SPDX-License-Identifier: AGPL-3.0-or-later
import MyPinsCore
import SwiftUI

struct DrawingLayer: View {
    @ObservedObject var store: ClipStore
    @Binding var board: PinBoard
    let done: () -> Void
    @AppStorage("inkColor") private var pigment = InkStroke.Pigment.red
    @AppStorage("inkWidth") private var width = 4.0
    @AppStorage("drawWithFinger") private var finger = UIDevice.current.userInterfaceIdiom == .phone
    @State private var eraser = false
    @State private var draft: InkStroke?
    @State private var erased: Set<UUID> = []
    @State private var undo: [Action] = []
    @State private var redo: [Action] = []
    @State private var replacements: [UUID: UUID] = [:]

    private enum Action {
        case add([InkStroke])
        case remove([InkStroke])
    }

    var body: some View {
        ZStack {
            CanvasInk(board: board, strokes: erased.isEmpty ? store.ink : store.ink.filter { !erased.contains($0.id) })
            if let draft {
                CanvasInk(board: board, strokes: [draft])
            }
            InkSurface(finger: finger, sample: sample, finish: finish, pan: { delta in
                board.origin.x += delta.x
                board.origin.y += delta.y
            }, zoom: { factor, anchor in board.zoom(by: factor, at: anchor) })
            .id(finger)
        }
        .overlay(alignment: .bottom) { palette }
        .onDisappear { finish(true) }
    }

    private var palette: some View {
        HStack(spacing: 0) {
            Menu {
                Picker("Color", selection: $pigment) {
                    ForEach(InkStroke.Pigment.allCases, id: \.rawValue) { color in
                        Label(color.rawValue.capitalized, systemImage: "circle.fill")
                            .foregroundStyle(color.color).tag(color)
                    }
                }
                Picker("Width", selection: $width) {
                    Text("Fine").tag(2.0)
                    Text("Medium").tag(4.0)
                    Text("Bold").tag(9.0)
                }
                Toggle("Draw with Finger", isOn: $finger)
            } label: {
                Circle().fill(pigment.color).frame(width: 24, height: 24)
                    .overlay(Circle().stroke(.secondary, lineWidth: 1))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Drawing color, width and touch settings")
            Button { eraser = false } label: { tool("Pen", "pencil.tip", !eraser) }
            Button { eraser = true } label: { tool("Stroke Eraser", "eraser", eraser) }
            Spacer(minLength: 0)
            Button { if let action = undo.popLast() { redo.append(apply(action)) } } label: {
                tool("Undo drawing", "arrow.uturn.backward", false)
            }.disabled(undo.isEmpty)
            Button { if let action = redo.popLast() { undo.append(apply(action)) } } label: {
                tool("Redo drawing", "arrow.uturn.forward", false)
            }.disabled(redo.isEmpty)
            Button("Done", action: done).font(.body.weight(.semibold)).padding(.horizontal, 8)
        }
        .font(.title3)
        .padding(.horizontal, 6)
        .background(.bar)
        .disabled(draft != nil || !erased.isEmpty)
    }

    private func tool(_ title: String, _ symbol: String, _ active: Bool) -> some View {
        Label(title, systemImage: symbol).labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .background(Color.accentColor.opacity(active ? 0.16 : 0), in: Circle())
    }

    private func sample(_ location: CGPoint, _ pressure: CGFloat) {
        let point = board.world(location)
        if eraser {
            for stroke in store.ink where !erased.contains(stroke.id) && stroke.touches(point, radius: 12 / board.zoom) {
                erased.insert(stroke.id)
            }
        } else {
            if draft == nil { draft = InkStroke(pigment: pigment) }
            draft?.append(point, width: width * pressure / board.zoom)
        }
    }

    private func finish(_ commit: Bool) {
        defer { draft = nil; erased.removeAll() }
        guard commit else { return }
        if let draft, !draft.samples.isEmpty {
            store.editInk(adding: [draft])
            undo.append(.remove([draft]))
        } else if !erased.isEmpty {
            let removed = store.ink.filter { erased.contains($0.id) }
            store.editInk(erasing: erased)
            undo.append(.add(removed))
        } else { return }
        if undo.count > 50 { undo.removeFirst() }
        redo.removeAll()
    }

    // A restored stroke gets a fresh identity, so an older synced erasure can't hide it.
    private func currentID(_ id: UUID) -> UUID {
        var result = id
        while let next = replacements[result] { result = next }
        return result
    }

    private func apply(_ action: Action) -> Action {
        switch action {
        case .add(let strokes):
            let copies = strokes.map { $0.copyForUndo() }
            for (source, copy) in zip(strokes, copies) {
                replacements[currentID(source.id)] = copy.id
            }
            store.editInk(adding: copies)
            return .remove(copies)
        case .remove(let strokes):
            store.editInk(erasing: Set(strokes.map { currentID($0.id) }))
            return .add(strokes)
        }
    }
}
