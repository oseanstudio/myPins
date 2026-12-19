// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreGraphics
import Foundation

/// Placements sync in the vault. Each device controls its own viewport.
public struct PinBoard: Codable, Equatable, Sendable {
    public struct Placement: Codable, Equatable, Sendable {
        public var center: CGPoint
        public var scale: CGFloat = 1
        public var angle: CGFloat = 0

        public var bounds: CGRect {
            let width = PinBoard.card.width * scale
            let height = PinBoard.card.height * scale
            let c = abs(cos(angle)), s = abs(sin(angle))
            let w = width * c + height * s, h = height * c + width * s
            return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        }

        public func contains(_ point: CGPoint) -> Bool {
            let x = point.x - center.x, y = point.y - center.y
            return abs(x * cos(angle) + y * sin(angle)) <= PinBoard.card.width * scale / 2
                && abs(y * cos(angle) - x * sin(angle)) <= PinBoard.card.height * scale / 2
        }
    }

    public static let card = CGSize(width: 210, height: 174)
    public var placements: [UUID: Placement] = [:]
    public var origin = CGPoint.zero
    public private(set) var zoom: CGFloat = 1
    private var columns = 4

    public init() {}

    public mutating func arrangeNew(_ ids: [UUID]) {
        if placements.isEmpty {
            columns = max(2, Int(ceil(sqrt(Double(ids.count) * 1.25))))
        }
        for id in ids where placements[id] == nil {
            let slot = placements.count
            placements[id] = Placement(center: CGPoint(
                x: CGFloat(slot % columns) * 234 + 130,
                y: CGFloat(slot / columns) * 198 + 112
            ))
        }
    }

    public enum Arrangement: String, CaseIterable, Sendable {
        case grid = "Grid", row = "Row", column = "Column", stack = "Stack"
    }

    /// Reposition only the requested cards. Keep rotation, scale and viewport intact.
    public mutating func arrange(_ ids: [UUID], as layout: Arrangement) {
        var seen = Set<UUID>()
        let keys = ids.filter { placements[$0] != nil && seen.insert($0).inserted }
        guard keys.count > 1 else { return }
        let bounds = keys.compactMap { placements[$0]?.bounds }
        let area = bounds.reduce(CGRect.null) { $0.union($1) }
        let cols: Int
        switch layout {
        case .grid: cols = Int(ceil(sqrt(Double(keys.count))))
        case .row, .stack: cols = keys.count
        case .column: cols = 1
        }
        let rows = (keys.count + cols - 1) / cols
        let dx: CGFloat = layout == .stack ? 16 : (bounds.map(\.width).max() ?? 0) + 24
        let dy: CGFloat = layout == .stack ? 12 : (bounds.map(\.height).max() ?? 0) + 24
        for (i, id) in keys.enumerated() {
            let x = CGFloat(i % cols) - CGFloat(cols - 1) / 2
            let y = layout == .stack ? x : CGFloat(i / cols) - CGFloat(rows - 1) / 2
            placements[id]?.center = CGPoint(x: area.midX + x * dx, y: area.midY + y * dy)
        }
    }

    public mutating func applyLayout(_ layout: PinBoard) {
        placements = layout.placements
        columns = layout.columns
    }

    mutating func resetViewport() {
        origin = .zero
        zoom = 1
    }

    public enum DragTool: Sendable { case move, resize, rotate }

    /// Gesture points are in viewport coordinates. Always start from the gesture's original layout.
    public func dragging(_ id: UUID, tool: DragTool, from start: CGPoint, to end: CGPoint) -> PinBoard {
        guard let item = placements[id] else { return self }
        var result = self
        let center = screen(item.center)
        let x = start.x - center.x, y = start.y - center.y
        let dx = end.x - center.x, dy = end.y - center.y
        switch tool {
        case .move:
            result.transform([id], around: item.center,
                             translation: CGSize(width: (dx - x) / zoom, height: (dy - y) / zoom))
        case .resize:
            guard hypot(x, y) > 1 else { return self }
            result.transform([id], around: item.center, scale: hypot(dx, dy) / hypot(x, y))
        case .rotate:
            result.transform([id], around: item.center, angle: atan2(dy, dx) - atan2(y, x))
        }
        return result
    }

    public func screen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * zoom + origin.x, y: point.y * zoom + origin.y)
    }

    public func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / zoom, y: (point.y - origin.y) / zoom)
    }

    public mutating func zoom(by factor: CGFloat, at cursor: CGPoint) {
        let anchor = world(cursor)
        zoom = min(10, max(0.005, zoom * factor))
        origin = CGPoint(x: cursor.x - anchor.x * zoom, y: cursor.y - anchor.y * zoom)
    }

    public mutating func frame(_ ids: Set<UUID>, in size: CGSize, ink: [InkStroke] = []) {
        let inkBounds = ink.reduce(CGRect.null) { $0.union($1.bounds) }
        let bounds = ids.compactMap { placements[$0]?.bounds }.reduce(inkBounds) { $0.union($1) }
        guard !bounds.isNull, size.width > 48, size.height > 48 else { return }
        zoom = max(0.005, min(2.5, (size.width - 48) / bounds.width, (size.height - 48) / bounds.height))
        origin = CGPoint(x: size.width / 2 - bounds.midX * zoom, y: size.height / 2 - bounds.midY * zoom)
    }

    public mutating func transform(_ ids: Set<UUID>, around pivot: CGPoint,
                                   translation: CGSize = .zero, scale: CGFloat = 1, angle: CGFloat = 0) {
        let c = cos(angle), s = sin(angle)
        for id in ids {
            guard var item = placements[id] else { continue }
            let x = item.center.x - pivot.x, y = item.center.y - pivot.y
            item.center = CGPoint(
                x: pivot.x + (x * c - y * s) * scale + translation.width,
                y: pivot.y + (x * s + y * c) * scale + translation.height
            )
            item.scale = min(12, max(0.1, item.scale * scale))
            item.angle += angle
            placements[id] = item
        }
    }
}
