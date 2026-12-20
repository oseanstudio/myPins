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
    static func queue(file: URL, type: UTType? = nil, name: String? = nil, folder: String? = nil, in inbox: URL) throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw CaptureError.unsupported }
        guard size <= 64 * 1024 * 1024 else { throw CaptureError.fileTooLarge }
        let resolvedType = type == nil || type == .data || type == .item ? (values.contentType ?? type ?? .data) : (type ?? .data)
        let suggestedName = name.map { URL(fileURLWithPath: $0).lastPathComponent } ?? file.lastPathComponent
        try IncomingPin(id: UUID(), text: nil, filename: suggestedName, typeIdentifier: resolvedType.identifier, folder: folder)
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

@MainActor
enum PinProvider {
    static func save(_ provider: NSItemProvider, folder: String? = nil, to inbox: URL) async throws {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await loadURL(from: provider), ["http", "https"].contains(url.scheme ?? "") {
            try IncomingPin.queue(text: url.absoluteString, folder: folder, in: inbox)
            return
        }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter { !$0.conforms(to: .html) && !$0.conforms(to: .rtf) }
        let media = types.first { $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .audio) || $0.conforms(to: .pdf) }
        let generic = types.first { $0.conforms(to: .data) && !$0.conforms(to: .text) && !$0.conforms(to: .url) }
        if let type = media ?? (types.contains { $0.conforms(to: .plainText) || $0.conforms(to: .fileURL) } ? nil : generic) {
            let name = provider.suggestedName
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable file, error in
                    do {
                        guard let file else { throw error ?? IncomingPin.CaptureError.unsupported }
                        try IncomingPin.queue(file: file, type: type, name: name, folder: folder, in: inbox)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            return
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = try? await loadURL(from: provider, type: .fileURL), url.isFileURL {
            try IncomingPin.queue(file: url, folder: folder, in: inbox)
            return
        }
        let text: String = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { @Sendable value, error in
                if let value = value as? NSString { continuation.resume(returning: value as String) }
                else { continuation.resume(throwing: error ?? IncomingPin.CaptureError.unsupported) }
            }
        }
        try IncomingPin.queue(text: text, folder: folder, in: inbox)
    }

    static func loadURL(from provider: NSItemProvider, type: UTType = .url) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { @Sendable value, error in
                if let url = value as? URL {
                    continuation.resume(returning: url)
                } else if let data = value as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: error ?? IncomingPin.CaptureError.unsupported)
                }
            }
        }
    }
}
