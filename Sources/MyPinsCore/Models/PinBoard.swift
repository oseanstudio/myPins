// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreGraphics
import Foundation

/// Placements sync in the vault. Each device controls its own viewport.
public struct PinBoard: Codable, Equatable, Sendable {
    public struct Placement: Codable, Equatable, Sendable {
        public var center: CGPoint
        public var scale: CGFloat = 1
        public var angle: CGFloat = 0
        var sourcePin: UUID?
        public internal(set) var group: UUID?
        // Retain the removal so an edit from a device with a stale view
        // cannot recreate a duplicate that has already been removed.
        var removed: Bool?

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
    // Optional for libraries written before collection layouts. The root is
    // still the fallback for any card without a collection-specific position.
    typealias Layouts = [String: [UUID: Placement]]
    var collectionLayouts: Layouts?

    func projected(into path: String?) -> PinBoard {
        var result = self
        result.collectionLayouts = nil
        if let path {
            result.placements = placements.filter { $0.value.sourcePin == nil }.mapValues {
                var inherited = $0
                inherited.group = nil
                return inherited
            }
            if let overrides = collectionLayouts?[path] {
                result.placements.merge(overrides) { _, local in local }
            }
        }
        return result
    }

    mutating func merge(_ incoming: PinBoard, changes: [String: Set<UUID>]) {
        for (path, ids) in changes {
            if path.isEmpty {
                for id in ids {
                    if let value = incoming.placements[id], placements[id]?.removed != true {
                        placements[id] = value
                    }
                }
            } else if let source = incoming.collectionLayouts?[path] {
                if collectionLayouts == nil { collectionLayouts = [:] }
                for id in ids {
                    if let value = source[id], collectionLayouts?[path]?[id]?.removed != true {
                        collectionLayouts?[path, default: [:]][id] = value
                    }
                }
            }
        }
    }

    mutating func commit(_ layout: PinBoard, changed: Set<UUID>, path: String?) {
        if let path {
            if collectionLayouts == nil { collectionLayouts = [:] }
            for id in changed {
                if let value = layout.placements[id], collectionLayouts?[path]?[id]?.removed != true {
                    collectionLayouts?[path, default: [:]][id] = value
                }
            }
        } else {
            merge(layout, changes: ["": changed])
        }
    }

    public var origin = CGPoint.zero
    public private(set) var zoom: CGFloat = 1
    private var columns = 4

    public init() {}

    @discardableResult
    public mutating func duplicatePlacement(_ id: UUID, as copy: UUID, offset: CGFloat = 28) -> Bool {
        guard placements[copy] == nil, var placement = placements[id], placement.removed != true else { return false }
        placement.sourcePin = placement.sourcePin ?? id
        placement.group = nil
        placement.center.x += offset
        placement.center.y += offset
        placements[copy] = placement
        return true
    }

    mutating func removeDuplicate(_ id: UUID) -> Bool {
        guard placements[id]?.sourcePin != nil, placements[id]?.removed != true else { return false }
        placements[id]?.removed = true
        return true
    }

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

    var hasGroups: Bool {
        placements.values.contains { $0.group != nil && $0.removed != true }
            || collectionLayouts?.values.contains { layout in
                layout.values.contains { $0.group != nil && $0.removed != true }
            } == true
    }

    public func expandingGroups(_ ids: Set<UUID>) -> Set<UUID> {
        let groups = Set(ids.compactMap { placements[$0]?.group })
        guard !groups.isEmpty else { return ids }
        return ids.union(placements.compactMap { id, item in
            guard item.removed != true, let group = item.group, groups.contains(group) else { return nil }
            return id
        })
    }

    @discardableResult
    public mutating func group(_ ids: Set<UUID>, among visible: Set<UUID>) -> Set<UUID> {
        let members = expandingGroups(ids).intersection(visible).filter { id in
            placements[id].map { $0.removed != true } ?? false
        }
        guard members.count > 1 else { return [] }
        let existing = Set(members.compactMap { placements[$0]?.group })
        if let first = existing.first, existing.count == 1, members.allSatisfy({ placements[$0]?.group == first }) {
            return []
        }
        let group = UUID()
        for id in members { placements[id]?.group = group }
        return members
    }

    @discardableResult
    public mutating func ungroup(_ ids: Set<UUID>) -> Set<UUID> {
        let members = expandingGroups(ids).filter { placements[$0]?.group != nil }
        for id in members { placements[id]?.group = nil }
        return members
    }

    public mutating func keepGroupsApart(moving ids: Set<UUID>, among visible: Set<UUID>) {
        let movingGroups = Set(ids.compactMap { placements[$0]?.group })
        guard !movingGroups.isEmpty else { return }
        let area = ids.compactMap { placements[$0]?.bounds }.reduce(CGRect.null) { $0.union($1) }
        guard !area.isNull else { return }
        var stationary = [UUID: CGRect]()
        for id in visible.subtracting(ids) {
            guard let item = placements[id], item.removed != true,
                  let group = item.group, !movingGroups.contains(group) else { continue }
            stationary[group] = stationary[group, default: .null].union(item.bounds)
        }
        let obstacles = stationary.values.map { $0.insetBy(dx: -12, dy: -12) }
        guard obstacles.contains(where: { $0.intersects(area) }) else { return }
        var offsets = [CGSize]()
        for obstacle in obstacles {
            if area.minY <= obstacle.maxY && area.maxY >= obstacle.minY {
                offsets.append(CGSize(width: obstacle.minX - area.maxX - 0.5, height: 0))
                offsets.append(CGSize(width: obstacle.maxX - area.minX + 0.5, height: 0))
            }
            if area.minX <= obstacle.maxX && area.maxX >= obstacle.minX {
                offsets.append(CGSize(width: 0, height: obstacle.minY - area.maxY - 0.5))
                offsets.append(CGSize(width: 0, height: obstacle.maxY - area.minY + 0.5))
            }
        }
        offsets.sort {
            let lhs = (abs($0.width) + abs($0.height), $0.width, $0.height)
            let rhs = (abs($1.width) + abs($1.height), $1.width, $1.height)
            return lhs < rhs
        }
        if let offset = offsets.first(where: { offset in
            let moved = area.offsetBy(dx: offset.width, dy: offset.height)
            return obstacles.allSatisfy { !$0.intersects(moved) }
        }) {
            transform(ids, around: .zero, translation: offset)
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

    public enum DragTool: Sendable, Equatable { case move, resize, rotate }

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
