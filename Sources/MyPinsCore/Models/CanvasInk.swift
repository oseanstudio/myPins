// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

public struct InkStroke: Codable, Identifiable, Equatable, Sendable {
    public enum Pigment: String, Codable, Sendable, CaseIterable {
        case graphite, white, red, orange, green, blue, violet

        public var color: Color {
            switch self {
            case .graphite: .black
            case .white: .white
            case .red: .red
            case .orange: .orange
            case .green: .green
            case .blue: .blue
            case .violet: .purple
            }
        }
    }

    public struct Sample: Codable, Equatable, Sendable {
        public let point: CGPoint
        public let width: CGFloat
    }

    public private(set) var id = UUID()
    public let pigment: Pigment
    public private(set) var samples: [Sample] = []
    public private(set) var bounds = CGRect.null
    public private(set) var created = Date()

    public init(pigment: Pigment) { self.pigment = pigment }

    public mutating func append(_ point: CGPoint, width: CGFloat) {
        guard point.x.isFinite, point.y.isFinite, width.isFinite, width > 0 else { return }
        if let last = samples.last, last.point == point { return }
        samples.append(Sample(point: point, width: width))
        bounds = bounds.union(CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width))
    }

    public func copyForUndo() -> InkStroke {
        var copy = self
        copy.id = UUID()
        return copy
    }

    public func touches(_ point: CGPoint, radius: CGFloat) -> Bool {
        guard bounds.insetBy(dx: -radius, dy: -radius).contains(point), var prior = samples.first else { return false }
        for sample in samples {
            let x = sample.point.x - prior.point.x, y = sample.point.y - prior.point.y
            let px = point.x - prior.point.x, py = point.y - prior.point.y
            let t = min(1, max(0, (px * x + py * y) / max(0.000001, x * x + y * y)))
            if hypot(px - t * x, py - t * y) <= radius + max(prior.width, sample.width) / 2 { return true }
            prior = sample
        }
        return false
    }
}

/// Immutable edits let two devices contribute independent strokes while offline.
struct InkEdit: Codable, Sendable {
    let id: UUID
    let added: [InkStroke]
    let erased: Set<UUID>

    init(added: [InkStroke], erased: Set<UUID>) {
        id = UUID()
        self.added = added
        self.erased = erased
    }

    static func visible(_ edits: [InkEdit]) -> [InkStroke] {
        let erased = Set(edits.flatMap(\.erased))
        var seen = Set<UUID>()
        return edits.flatMap(\.added).filter { !erased.contains($0.id) && seen.insert($0.id).inserted }
            .sorted { $0.created == $1.created ? $0.id.uuidString < $1.id.uuidString : $0.created < $1.created }
    }
}

public struct CanvasInk: View {
    let board: PinBoard
    let strokes: [InkStroke]

    public init(board: PinBoard, strokes: [InkStroke]) {
        self.board = board
        self.strokes = strokes
    }

    public var body: some View {
        Canvas { context, size in
            let area = CGRect(origin: board.world(.zero),
                              size: CGSize(width: size.width / board.zoom, height: size.height / board.zoom))
            context.translateBy(x: board.origin.x, y: board.origin.y)
            context.scaleBy(x: board.zoom, y: board.zoom)
            for stroke in strokes where stroke.bounds.intersects(area) {
                guard var previous = stroke.samples.first else { continue }
                var path = Path()
                var dots = Path()
                dots.addEllipse(in: CGRect(x: previous.point.x - previous.width / 2,
                                           y: previous.point.y - previous.width / 2,
                                           width: previous.width, height: previous.width))
                for sample in stroke.samples.dropFirst() {
                    let a = previous.point, b = sample.point
                    let length = max(0.000001, hypot(a.x - b.x, a.y - b.y))
                    let nx = (b.y - a.y) / length / 2, ny = (a.x - b.x) / length / 2
                    path.move(to: CGPoint(x: a.x + nx * previous.width, y: a.y + ny * previous.width))
                    path.addLine(to: CGPoint(x: b.x + nx * sample.width, y: b.y + ny * sample.width))
                    path.addLine(to: CGPoint(x: b.x - nx * sample.width, y: b.y - ny * sample.width))
                    path.addLine(to: CGPoint(x: a.x - nx * previous.width, y: a.y - ny * previous.width))
                    path.closeSubpath()
                    dots.addEllipse(in: CGRect(x: b.x - sample.width / 2, y: b.y - sample.width / 2,
                                               width: sample.width, height: sample.width))
                    previous = sample
                }
                context.fill(dots, with: .color(stroke.pigment.color))
                context.fill(path, with: .color(stroke.pigment.color))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
