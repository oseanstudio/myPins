// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct GalleryScope: Hashable, Sendable {
    var filter: ClipFilter = .all
    var folders: Set<String> = []
    var stack: [String] = []
    var query = ""
}

/// Keep anchor identifiers in memory only. Scrolling never publishes store changes.
@MainActor final class GalleryMemory {
    private var offsets = [GalleryScope: UUID]()
    private var order = [GalleryScope]()
    private var infinity = [GalleryScope: InfinityViewport]()
    private var infinityOrder = [GalleryScope]()

    struct InfinityViewport: Equatable {
        var pan = CGSize.zero
        var scale: CGFloat = 1
    }

    func remember(_ id: UUID, in scope: GalleryScope) {
        guard offsets[scope] != id else { return }
        if order.last != scope {
            order.removeAll { $0 == scope }
            order.append(scope)
            if order.count > 128 { offsets.removeValue(forKey: order.removeFirst()) }
        }
        offsets[scope] = id
    }

    func anchor(in scope: GalleryScope, pins: [Clip]) -> UUID? {
        guard let id = offsets[scope], pins.contains(where: { $0.id == id }) else { return pins.first?.id }
        return id
    }

    func rememberInfinity(_ viewport: InfinityViewport, in scope: GalleryScope) {
        guard infinity[scope] != viewport else { return }
        if infinityOrder.last != scope {
            infinityOrder.removeAll { $0 == scope }
            infinityOrder.append(scope)
            if infinityOrder.count > 128 { infinity.removeValue(forKey: infinityOrder.removeFirst()) }
        }
        infinity[scope] = viewport
    }

    func infinityViewport(in scope: GalleryScope) -> InfinityViewport {
        infinity[scope] ?? InfinityViewport()
    }

    func clear() {
        offsets.removeAll()
        order.removeAll()
        infinity.removeAll()
        infinityOrder.removeAll()
    }
}

struct VisibleAnchor: Equatable, Sendable {
    let id: UUID
    let y: CGFloat
    let x: CGFloat
}

struct TopPin: PreferenceKey {
    static let defaultValue: VisibleAnchor? = nil
    static func reduce(value: inout VisibleAnchor?, nextValue: () -> VisibleAnchor?) {
        guard let candidate = nextValue() else { return }
        if let old = value, old.y < candidate.y || old.y == candidate.y && old.x <= candidate.x { return }
        value = candidate
    }
}
