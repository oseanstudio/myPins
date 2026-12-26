// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Records only metadata. Undoing an addition moves it to Trash so it can
/// always be recovered and pending media downloads can finish safely.
struct PinEdit: Sendable {
    let before: Clip
    let after: Clip

    enum Conflict: LocalizedError {
        case changed
        var errorDescription: String? { "An affected pin or collection changed. Refresh the library before editing it again." }
    }

    static func added(_ pin: Clip) -> Self {
        var previous = pin
        previous.trashedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        return .init(before: previous, after: pin)
    }

    var label: String {
        if before.trashedAt != after.trashedAt { return after.trashedAt == nil ? "Restore" : "Move to Trash" }
        if before.isFavorite != after.isFavorite { return "Favorite" }
        if before.isArchived != after.isArchived { return "Archive" }
        if before.paths != after.paths { return "Move Pins" }
        if before.tags != after.tags { return "Tags" }
        if before.title != after.title { return "Rename" }
        if before.savedAt != after.savedAt { return "Restore Original Add Date" }
        return "Edit Pins"
    }

    func applying(to current: Clip, redo: Bool) throws -> Clip {
        let from = redo ? before : after
        let to = redo ? after : before
        guard current.id == from.id, from.id == to.id else { throw Conflict.changed }
        var result = current
        func apply<T: Equatable>(_ field: WritableKeyPath<Clip,T>) throws {
            if from[keyPath: field] == to[keyPath: field] { return }
            guard current[keyPath: field] == from[keyPath: field] else { throw Conflict.changed }
            result[keyPath: field] = to[keyPath: field]
        }
        try apply(\.url)
        try apply(\.savedAt)
        try apply(\.title)
        try apply(\.postText)
        try apply(\.rawExtractedText)
        try apply(\.notes)
        try apply(\.context)
        try apply(\.linkAppearance)
        try apply(\.websiteSnapshot)
        try apply(\.sourceLinks)
        try apply(\.uploaderHandle)
        try apply(\.uploaderDisplayName)
        try apply(\.isFavorite)
        try apply(\.isArchived)
        try apply(\.trashedAt)
        try apply(\.tags)
        try apply(\.stackPath)
        if from.paths != to.paths {
            guard current.paths == from.paths else { throw Conflict.changed }
            result.folder = to.folder
            result.additionalFolders = to.additionalFolders
        }
        if from.media != to.media {
            if from.media.map(\.sha256) != to.media.map(\.sha256) {
                guard from.imageOriginals != to.imageOriginals, current.imageOriginals == from.imageOriginals
                    else { throw Conflict.changed }
                result.visual = to.visual
            }
            try apply(\.imageOriginals)
            try apply(\.media)
        }
        return result
    }
}

/// Limit undo conflicts to affected paths. A change on another board must
/// survive replay. Never silently erase newer edits made to the copy.
struct LayoutChange: Sendable {
    let before: PinBoard.Layouts
    let after: PinBoard.Layouts

    var paths: Set<String> { Set(before.keys).union(after.keys) }

    func apply(to board: inout PinBoard, redo: Bool) throws {
        var layouts = board.collectionLayouts ?? [:]
        let expected = redo ? before : after
        let target = redo ? after : before
        for path in paths {
            guard layouts[path] == expected[path] else { throw PinEdit.Conflict.changed }
            layouts[path] = target[path]
        }
        board.collectionLayouts = layouts.isEmpty ? nil : layouts
    }
}

struct LibraryEdit: Sendable {
    let id = UUID()
    let title: String
    let pins: [PinEdit]
    var folders: (before: [String], after: [String])?
    var tags: (before: TagFolders, after: TagFolders)?
    var layouts: LayoutChange?
    var search: (before: String, after: String)?
    var requireUnchangedOnRedo = false
}

struct LibraryHistory {
    private(set) var undo = [LibraryEdit]()
    private(set) var redo = [LibraryEdit]()

    mutating func record(_ edit: LibraryEdit) {
        redo.removeAll()
        undo.append(edit)
        while undo.count > 30 || undo.reduce(0, { $0 + $1.pins.count }) > 5000 && undo.count > 1 {
            undo.removeFirst()
        }
    }

    mutating func removeDeleted(_ id: UUID) {
        undo.removeAll { edit in edit.pins.contains { $0.before.id == id } }
        redo.removeAll { edit in edit.pins.contains { $0.before.id == id } }
    }

    mutating func discard(redoing: Bool) {
        if redoing { _ = redo.popLast() } else { _ = undo.popLast() }
    }

    mutating func finish(redoing: Bool) {
        if redoing, let edit = redo.popLast() { undo.append(edit) }
        else if !redoing, let edit = undo.popLast() { redo.append(edit) }
    }
}
