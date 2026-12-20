// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Paths in this type are relative to the connected folder, never to a vault.
struct ReferenceFiles: Sendable {
    let root: URL

    struct Move: Sendable {
        let from, to: URL
        let device, inode: UInt64
    }

    private func component(_ name: String) throws -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("."), !value.contains("/"), !value.contains(":"),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !["info","library"].contains((value as NSString).pathExtension.lowercased())
        else { throw CocoaError(.fileWriteInvalidFileName) }
        return value
    }

    func directory(_ path: String?) throws -> URL {
        var folder = root
        func check(_ url: URL) throws {
            let attrs = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
            guard attrs.isDirectory == true, attrs.isSymbolicLink == false, attrs.isPackage != true,
                  ReferenceItem.acceptsCopies(url) else { throw CocoaError(.fileWriteNoPermission) }
        }
        try check(folder)
        if let path {
            for part in path.components(separatedBy: "/") {
                guard try component(part) == part else { throw CocoaError(.fileWriteInvalidFileName) }
                folder.appendPathComponent(part, isDirectory: true)
                try check(folder)
            }
        }
        return folder
    }

    func create(_ name: String, under path: String?) throws -> String {
        let value = try component(name)
        let target = try directory(path).appendingPathComponent(value, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        return [path, value].compactMap { $0 }.joined(separator: "/")
    }

    private func identity(_ file: URL) throws -> (UInt64, UInt64) {
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber else { throw CocoaError(.fileWriteNoPermission) }
        return (device.uint64Value, inode.uint64Value)
    }

    private func validateParent(_ file: URL) throws {
        let parent = file.deletingLastPathComponent().pathComponents
        // Foundation's enumerator can expand the system /var alias to /private/var.
        // Only normalize the trusted root. Check every component below it for links.
        let base = root.pathComponents
        let relative: ArraySlice<String>
        if parent.starts(with: base) {
            relative = parent.dropFirst(base.count)
        } else if base.starts(with: ["/", "var"]), parent.starts(with: ["/", "private", "var"]),
                  parent.dropFirst(2).starts(with: base.dropFirst()) {
            relative = parent.dropFirst(base.count + 1)
        } else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard file.isFileURL,
              !file.pathComponents.contains(".."),
              !file.lastPathComponent.hasPrefix(".") else { throw CocoaError(.fileWriteNoPermission) }
        let checked = try directory(relative.isEmpty ? nil : relative.joined(separator: "/"))
        guard checked.resolvingSymlinksInPath().path == file.deletingLastPathComponent().resolvingSymlinksInPath().path
        else { throw CocoaError(.fileWriteNoPermission) }
    }

    func move(_ item: ReferenceItem, into path: String?, rename: String? = nil) throws -> Move {
        let file = item.id
        try validateParent(file)
        let (device, inode) = try identity(file)
        var target = try directory(path)
        if let rename {
            target.appendPathComponent(try component(rename))
            if !file.pathExtension.isEmpty { target.appendPathExtension(file.pathExtension) }
        } else {
            target.appendPathComponent(file.lastPathComponent)
        }
        guard target.path != file.path, !FileManager.default.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at: file, to: target)
        return Move(from: file, to: target, device: device, inode: inode)
    }

    func undo(_ move: Move) throws {
        try validateParent(move.from)
        try validateParent(move.to)
        guard try identity(move.to) == (move.device, move.inode) else { throw CocoaError(.fileWriteNoPermission) }
        guard !FileManager.default.fileExists(atPath: move.from.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at: move.to, to: move.from)
    }
}
