// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import Observation
import SwiftUI

@MainActor @Observable
final class CanvasSession {
    enum Operation: String {
        case move = "Move", rotate = "Rotate", scale = "Scale"
    }

    static let shortcuts = [
        ["Option + Select All key", "Deselect all"],
        ["X / Y", "Constrain movement to an axis"],
        ["Click / Return", "Apply transform"],
        ["Esc / Right-click", "Cancel transform"],
        ["Shift-click", "Add or remove a pin"],
        ["Home", "Frame all"],
        ["Drag background / MMB", "Pan"],
        ["Wheel / Pinch", "Zoom around pointer"],
        ["⌘Z / ⇧⌘Z", "Undo or redo arrangement"]
    ]

    static let actions = ["Select All", "Move", "Rotate", "Scale", "Frame Selection"]
    static let defaults = ["a", "g", "r", "s", "."]
    var bindings = UserDefaults.standard.stringArray(forKey: "CanvasBindings")
        .flatMap { keys in
            keys.count == CanvasSession.actions.count && Set(keys).count == keys.count &&
                keys.allSatisfy { CanvasSession.allowed.contains($0) } ? keys : nil
        } ?? CanvasSession.defaults
    static let allowed = "abcdefghijklmnopqrstuvwxyz.".map { String($0) }

    func bind(_ key: String, to index: Int) {
        guard Self.allowed.contains(key), bindings.indices.contains(index) else { return }
        if let other = bindings.firstIndex(of: key) {
            bindings.swapAt(index, other)
        } else {
            bindings[index] = key
        }
        UserDefaults.standard.set(bindings, forKey: "CanvasBindings")
    }

    func restoreBindings() {
        bindings = Self.defaults
        UserDefaults.standard.removeObject(forKey: "CanvasBindings")
    }

    var board = PinBoard()
    var selection: Set<UUID> = []
    var size: CGSize = .zero
    var frameOnNextChange = false
    private(set) var operation: Operation?
    private var ids: [UUID] = []
    private weak var store: ClipStore?
    private var storageKey = ""
    private var initial: PinBoard?
    private(set) var transientCopy: (id: UUID, source: UUID)?
    private var start = CGPoint.zero
    private var pivot = CGPoint.zero
    private var axis: String?
    private var history: [PinBoard] = []
    private var future: [PinBoard] = []
    private var pendingSave: Task<Void, Never>?

    func load(_ ids: [UUID], store: ClipStore) {
        guard let vault = store.vaultStatus?.vaultURL else { return }
        self.store = store
        let key = "PinBoard." + VaultCrypto.sha256Hex(Data(vault.standardizedFileURL.path.utf8))
        let scopedKey = store.canvasCollection.map { key + "." + VaultCrypto.sha256Hex(Data($0.utf8)) } ?? key
        if storageKey != scopedKey {
            storageKey = scopedKey
            board = UserDefaults.standard.data(forKey: scopedKey).flatMap { try? JSONDecoder().decode(PinBoard.self, from: $0) } ?? PinBoard()
            history = []
            future = []
            selection = []
        }
        if operation != nil { finish(cancel: true) }
        self.ids = ids
        selection.formIntersection(ids)
        let empty = board.placements.isEmpty
        if !store.board.placements.isEmpty { board.applyLayout(store.board) }
        board.arrangeNew(ids)
        if empty || frameOnNextChange { frameAll() }
        frameOnNextChange = false
        persist()
    }

    func receive(_ layout: PinBoard) {
        guard operation == nil, !layout.placements.isEmpty else { return }
        var updated = layout
        updated.arrangeNew(ids)
        guard board.placements != updated.placements else { return }
        board.applyLayout(updated)
        history.removeAll()
        future.removeAll()
        frameAll()
    }

    func isVisible(_ placement: PinBoard.Placement, in size: CGSize) -> Bool {
        let rect = placement.bounds
        return CGRect(origin: board.screen(rect.origin), size: CGSize(width: rect.width * board.zoom,
                                                                      height: rect.height * board.zoom))
            .intersects(CGRect(origin: .zero, size: size))
    }

    func hit(_ point: CGPoint) -> UUID? {
        let location = board.world(point)
        return ids.reversed().first { board.placements[$0]?.contains(location) == true }
    }

    func selectAll(_ select: Bool) {
        selection = select ? Set(ids) : []
    }

    func frameAll() {
        board.frame(Set(ids), in: size, ink: store?.ink ?? [])
        persist()
    }

    func randomFocus() {
        let candidates = ids.filter { !selection.contains($0) }
        if let id = candidates.randomElement() ?? ids.randomElement() {
            selection = [id]
            frameSelection()
        }
    }

    func frameSelection() {
        board.frame(selection, in: size)
        persist()
    }

    func zoom(_ factor: CGFloat, at point: CGPoint? = nil) {
        guard operation == nil else { return }
        board.zoom(by: factor, at: point ?? CGPoint(x: size.width / 2, y: size.height / 2))
        persist()
    }

    func pan(_ delta: CGSize) {
        guard operation == nil else { return }
        board.origin.x += delta.width
        board.origin.y += delta.height
        persist()
    }

    func begin(_ mode: Operation, at point: CGPoint) {
        guard !selection.isEmpty, operation == nil else { return }
        selection = board.expandingGroups(selection).intersection(ids)
        let rect = selection.compactMap { board.placements[$0]?.bounds }.reduce(CGRect.null) { $0.union($1) }
        guard !rect.isNull else { return }
        pivot = CGPoint(x: rect.midX, y: rect.midY)
        initial = board
        operation = mode
        axis = nil
        start = point
    }

    func beginCopy(_ id: UUID, at point: CGPoint) -> Bool {
        guard operation == nil else { return false }
        let copy = UUID()
        guard board.duplicatePlacement(id, as: copy, offset: 0) else { return false }
        transientCopy = (copy, id)
        selection = [copy]
        begin(.move, at: point)
        return true
    }

    func constrain(_ value: String, at point: CGPoint) {
        guard operation == .move else { return }
        axis = axis == value ? nil : value
        update(at: point)
    }

    func update(at point: CGPoint) {
        guard var result = initial, let operation else { return }
        let center = result.screen(pivot)
        let dx = point.x - center.x, dy = point.y - center.y
        let x = start.x - center.x, y = start.y - center.y
        switch operation {
        case .move:
            let delta = CGSize(width: axis == "y" ? 0 : (point.x - start.x) / result.zoom,
                               height: axis == "x" ? 0 : (point.y - start.y) / result.zoom)
            result.transform(selection, around: pivot, translation: delta)
        case .rotate:
            let turn = hypot(x, y) < 4 ? (point.x - start.x) / 100 : atan2(dy, dx) - atan2(y, x)
            result.transform(selection, around: pivot, angle: turn)
        case .scale:
            let radius = hypot(x, y)
            let factor = radius < 8 ? exp((point.x - start.x) / 120) : hypot(dx, dy) / radius
            result.transform(selection, around: pivot, scale: min(12, max(0.05, factor)))
        }
        board = result
    }

    func editGroups(joining: Bool) {
        guard operation == nil else { return }
        let previous = board
        let changed = joining ? board.group(selection, among: Set(ids)) : board.ungroup(selection)
        guard !changed.isEmpty else { return }
        initial = previous
        selection = changed
        finish(cancel: false)
    }

    func arrange(_ layout: PinBoard.Arrangement) {
        guard operation == nil, selection.count > 1 else { return }
        initial = board
        board.arrange(ids.filter(selection.contains), as: layout)
        finish(cancel: false)
        frameSelection()
    }

    func finish(cancel: Bool) {
        if let copy = transientCopy {
            transientCopy = nil
            initial = nil
            operation = nil
            if cancel {
                board.placements.removeValue(forKey: copy.id)
                selection = [copy.source]
            } else if let store {
                store.commitBoard(board, changed: [copy.id])
                load(store.canvasItems.map(\.id), store: store)
            }
            persist(immediately: true)
            return
        }
        if let initial {
            if cancel { board = initial }
            else if initial != board {
                if operation == .move { board.keepGroupsApart(moving: selection, among: Set(ids)) }
                store?.commitBoard(board, changed: selection)
                history.append(initial)
                if history.count > 32 { history.removeFirst() }
                future.removeAll()
            }
        }
        initial = nil
        operation = nil
        persist(immediately: true)
    }

    func undo(redo: Bool) {
        guard operation == nil else { return }
        let old = board
        if redo {
            guard let next = future.popLast() else { return }
            history.append(board)
            board = next
        } else {
            guard let previous = history.popLast() else { return }
            future.append(board)
            board = previous
        }
        board.arrangeNew(ids)
        let changes = board.placements.keys.filter { board.placements[$0] != old.placements[$0] }
        store?.commitBoard(board, changed: Set(changes))
        persist()
    }

    private func persist(immediately: Bool = false) {
        guard !storageKey.isEmpty, operation == nil else { return }
        pendingSave?.cancel()
        if immediately {
            saveLayout()
        } else {
            pendingSave = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                self?.saveLayout()
            }
        }
    }

    private func saveLayout() {
        if let data = try? JSONEncoder().encode(board) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

struct CanvasInput: NSViewRepresentable {
    let session: CanvasSession
    let preview: (UUID) -> Void
    let open: (UUID) -> Void

    func makeNSView(context: Context) -> InputView {
        let view = InputView(session: session, open: open)
        view.preview = preview
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.open = open
        view.preview = preview
    }

    final class InputView: NSView {
        let session: CanvasSession
        var preview: ((UUID) -> Void)?
        var open: (UUID) -> Void
        private var panStart: CGPoint?
        private var draggingPins = false
        private var copyStart: (id: UUID, position: CGPoint)?
        private var tracking: NSTrackingArea?

        init(session: CanvasSession, open: @escaping (UUID) -> Void) {
            self.session = session
            self.open = open
            super.init(frame: .zero)
            setAccessibilityLabel("Pin canvas")
        }

        required init?(coder: NSCoder) { nil }
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        override func resignFirstResponder() -> Bool {
            copyStart = nil
            session.finish(cancel: true)
            draggingPins = false
            panStart = nil
            return super.resignFirstResponder()
        }

        private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if session.operation != nil {
                session.finish(cancel: false)
                return
            }
            let cursor = point(event)
            guard let id = session.hit(cursor) else {
                session.selection.removeAll()
                panStart = cursor
                return
            }
            if event.clickCount == 2 { open(id); return }
            if event.modifierFlags.contains(.option) {
                copyStart = (id, cursor)
                return
            }
            let group = session.board.expandingGroups([id])
            if event.modifierFlags.contains(.shift) {
                if session.selection.contains(id) { session.selection.subtract(group); return }
                session.selection.formUnion(group)
            } else if !session.selection.contains(id) {
                session.selection = group
            }
            draggingPins = true
            session.begin(.move, at: cursor)
        }

        override func mouseDragged(with event: NSEvent) {
            let position = point(event)
            if let copy = copyStart {
                guard hypot(position.x - copy.position.x, position.y - copy.position.y) >= 5 else { return }
                copyStart = nil
                draggingPins = session.beginCopy(copy.id, at: copy.position)
            }
            if let start = panStart {
                session.pan(CGSize(width: position.x - start.x, height: position.y - start.y))
                panStart = position
            } else if draggingPins {
                session.update(at: position)
            }
        }

        override func mouseUp(with event: NSEvent) {
            copyStart = nil
            if draggingPins { session.finish(cancel: false) }
            draggingPins = false
            panStart = nil
        }

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 {
                window?.makeFirstResponder(self)
                panStart = point(event)
            }
        }

        override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
        override func otherMouseUp(with event: NSEvent) { panStart = nil }

        override func mouseMoved(with event: NSEvent) {
            if !draggingPins { session.update(at: point(event)) }
        }

        override func rightMouseDown(with event: NSEvent) {
            if session.operation != nil { session.finish(cancel: true) }
        }

        override func scrollWheel(with event: NSEvent) {
            if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.control) {
                session.pan(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
            } else {
                session.zoom(exp(event.scrollingDeltaY * 0.08), at: point(event))
            }
        }

        override func magnify(with event: NSEvent) { session.zoom(1 + event.magnification, at: point(event)) }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.modifierFlags.contains(.command),
                  event.charactersIgnoringModifiers?.lowercased() == "z" else {
                return super.performKeyEquivalent(with: event)
            }
            session.undo(redo: event.modifierFlags.contains(.shift))
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.command), let window else { super.keyDown(with: event); return }
            let cursor = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if event.keyCode == 53 {
                if !event.isARepeat {
                    if session.operation != nil { session.finish(cancel: true) }
                    else if !session.selection.isEmpty { session.selection.removeAll() }
                    else if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
                }
                return
            }
            if event.keyCode == 36 || event.keyCode == 76 { session.finish(cancel: false); return }
            if session.operation != nil {
                if key == "x" || key == "y" { session.constrain(key, at: cursor) }
                return
            }
            if event.keyCode == 49, !event.isARepeat {
                if let id = session.selection.first ?? session.hit(cursor) { preview?(id) }
                return
            }
            if key == "r" && event.modifierFlags.contains(.shift) { session.randomFocus(); return }
            if event.keyCode == 115 { session.frameAll(); return }
            switch session.bindings.firstIndex(of: key) {
            case 0: session.selectAll(!event.modifierFlags.contains(.option))
            case 1: session.begin(.move, at: cursor)
            case 2: session.begin(.rotate, at: cursor)
            case 3: session.begin(.scale, at: cursor)
            case 4: session.frameSelection()
            default: super.keyDown(with: event)
            }
        }
    }
}
