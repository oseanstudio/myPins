// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum CollectionChange: Sendable {
    case move(String), rename(String), remove, archive, before(String)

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
        var history: LibraryEdit? = nil

        func update(_ clip: inout Clip) -> Bool {
            guard clip.paths.contains(where: { changed[$0] != nil }) else { return false }
            if archive {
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