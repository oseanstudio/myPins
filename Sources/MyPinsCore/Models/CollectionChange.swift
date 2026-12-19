// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum CollectionChange: Sendable {
    case duplicate, move(String), rename(String), remove, archive, before(String)

    enum Failure: LocalizedError {
        case invalid, collision, pending
        var errorDescription: String? {
            switch self {
            case .invalid: "Choose a different name or destination outside the selected folders."
            case .collision: "A collection with that name already exists there."
            case .pending: "Some pin records are still syncing. Try again when sync finishes."
            }
        }
    }

    struct Plan: Sendable {
        let order: [String]
        let changed: [String:String]
        let archive: Bool
        var duplicate = false
        var history: LibraryEdit? = nil

        func layoutChange(on board: PinBoard, clips: [Clip]) -> LayoutChange? {
            let mappings = changed.filter { $0.key != $0.value }
            let affected = Set(mappings.keys).union(mappings.values).subtracting([""])
            let original = (board.collectionLayouts ?? [:]).filter { affected.contains($0.key) }
            var next = original
            if !duplicate {
                for path in mappings.keys { next[path] = nil }
            }
            for (source, target) in mappings where !target.isEmpty {
                var layout = original[source] ?? [:]
                if duplicate {
                    // Snapshot inherited positions too, including descendants and
                    // hidden pins. Later root edits must not move either copy.
                    for pin in clips where pin.paths.contains(where: { $0 == source || $0.hasPrefix(source + "/") }) {
                        if layout[pin.id] == nil { layout[pin.id] = board.placements[pin.id] }
                    }
                    if !layout.isEmpty { next[source] = layout }
                }
                next[target] = layout.isEmpty ? nil : layout
            }
            guard original != next else { return nil }
            return LayoutChange(before: original, after: next)
        }

        func update(_ clip: inout Clip) -> Bool {
            guard clip.paths.contains(where: { changed[$0] != nil }) else { return false }
            if duplicate {
                let copies = clip.paths.compactMap { changed[$0] }
                clip.additionalFolders = (clip.additionalFolders ?? []) + copies
            } else if archive {
                guard !clip.isArchived else { return false }
                clip.isArchived = true
            } else {
                let paths = clip.paths.map { changed[$0] ?? $0 }.filter { !$0.isEmpty }
                clip.folder = paths.first
                clip.additionalFolders = paths.count > 1 ? Array(paths.dropFirst()) : nil
            }
            return true
        }
    }

    func plan(_ selection: Set<String>, paths: [String]) throws -> Plan {
        let all = CollectionTree.ordered(paths)
        guard !selection.isEmpty, selection.isSubset(of: Set(all)) else { throw Failure.invalid }
        var roots = [String]()
        for path in all where selection.contains(path) {
            if !roots.contains(where: { path.hasPrefix($0 + "/") }) { roots.append(path) }
        }
        let target: String
        var archive = false
        switch self {
        case .duplicate:
            guard roots.count == 1 else { throw Failure.invalid }
            let root = roots[0]
            let branch = all.filter { $0 == root || $0.hasPrefix(root + "/") }
            guard let last = branch.last, let index = all.firstIndex(of: last) else { throw Failure.invalid }
            var number = 1
            var copy = root + " Copy"
            while all.contains(where: { $0.caseInsensitiveCompare(copy) == .orderedSame }) {
                number += 1
                copy = root + " Copy " + String(number)
            }
            let copies = branch.map { copy + $0.dropFirst(root.count) }
            var order = all
            order.insert(contentsOf: copies, at: index + 1)
            let changes = Dictionary(uniqueKeysWithValues: zip(branch,copies))
            return Plan(order: order, changed: changes, archive: false, duplicate: true)
        case .move(let parent): target = parent
        case .before(let sibling):
            guard all.contains(sibling), !roots.contains(sibling) else { throw Failure.invalid }
            target = sibling.split(separator: "/").dropLast().joined(separator: "/")
        case .rename(let name):
            guard roots.count == 1, !name.contains("/"), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw Failure.invalid }
            target = roots[0].split(separator: "/").dropLast().joined(separator: "/")
        case .archive: archive = true; target = ""
        case .remove: target = ""
        }
        guard target.isEmpty || all.contains(target) && !roots.contains(where: { target == $0 || target.hasPrefix($0 + "/") })
            else { throw Failure.invalid }
        var changes = [String:String]()
        for root in roots {
            let leaf: String
            if case .rename(let name) = self { leaf = name.trimmingCharacters(in: .whitespacesAndNewlines) }
            else { leaf = String(root.split(separator: "/").last ?? "") }
            let replacement = target.isEmpty ? leaf : target + "/" + leaf
            for path in all where path == root || path.hasPrefix(root + "/") {
                switch self {
                case .remove: changes[path] = ""
                case .archive: changes[path] = path
                default: changes[path] = replacement + path.dropFirst(root.count)
                }
            }
        }
        var remaining = all.filter { changes[$0] == nil }
        let moved = all.compactMap { changes[$0] }.filter { !$0.isEmpty }
        var occupied = Set(remaining.map { $0.lowercased() })
        if !archive {
            for name in moved where !occupied.insert(name.lowercased()).inserted { throw Failure.collision }
        }
        switch self {
        case .before(let sibling):
            guard let index = remaining.firstIndex(of: sibling) else { throw Failure.invalid }
            remaining.insert(contentsOf: moved, at: index)
        case .rename, .archive: remaining = all.map { changes[$0] ?? $0 }
        default: remaining += moved
        }
        return Plan(order: CollectionTree.ordered(remaining), changed: changes, archive: archive)
    }
}