// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import UniformTypeIdentifiers

struct IncomingPin: Codable, Identifiable, Sendable {
    let id: UUID
    let text: String?
    let filename: String?
    let typeIdentifier: String?
    var folder: String? = nil

    enum CaptureError: LocalizedError {
        case unsupported, fileTooLarge, inboxUnavailable

        var errorDescription: String? {
            switch self {
            case .unsupported: "Share a link, text, or a file myPins can read."
            case .fileTooLarge: "myPins can save shared files up to 64 MB."
            case .inboxUnavailable: "The myPins share inbox is unavailable."
            }
        }
    }

    static func appInbox() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("myPins/Share Inbox", isDirectory: true)
    }

    static var sharedInbox: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MyPinsAppGroup") as? String, !group.isEmpty else {
            return nil
        }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Share Inbox", isDirectory: true)
    }

    static func queue(text: String, folder: String? = nil, in inbox: URL) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 1_048_576 else { throw CaptureError.unsupported }
        try IncomingPin(id: UUID(), text: value, filename: nil, typeIdentifier: nil, folder: folder).queue(in: inbox)
    }

    /// Temporary representation URLs must be copied before their provider's callback returns.
    static func queue(file: URL, type: UTType? = nil, name: String? = nil, in inbox: URL) throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw CaptureError.unsupported }
        guard size <= 64 * 1024 * 1024 else { throw CaptureError.fileTooLarge }
        let resolvedType = type ?? values.contentType ?? .data
        let suggestedName = name.map { URL(fileURLWithPath: $0).lastPathComponent } ?? file.lastPathComponent
        try IncomingPin(id: UUID(), text: nil, filename: suggestedName, typeIdentifier: resolvedType.identifier)
            .queue(in: inbox, attachment: file)
    }

    private func queue(in inbox: URL, attachment: URL? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let staging = inbox.appendingPathComponent("." + id.uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        if let attachment {
            let target = staging.appendingPathComponent("attachment")
            try fm.copyItem(at: attachment, to: target)
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        }
        try JSONEncoder().encode(self).write(
            to: staging.appendingPathComponent("capture.json"), options: [.atomic, .completeFileProtection]
        )
        try fm.moveItem(at: staging, to: inbox.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    static func pending(in inbox: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
            ).filter { UUID(uuidString: $0.lastPathComponent) != nil }.sorted {
                let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return a < b
            }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    static func read(from directory: URL) throws -> Self {
        let data = try Data(contentsOf: directory.appendingPathComponent("capture.json"))
        let pin = try JSONDecoder().decode(Self.self, from: data)
        guard pin.id.uuidString == directory.lastPathComponent else { throw CaptureError.unsupported }
        return pin
    }
}
