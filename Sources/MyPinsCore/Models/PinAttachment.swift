// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import UniformTypeIdentifiers

public struct PinAttachment: Sendable {
    public let data: Data
    public let mimeType: String
    public let kind: MediaKind
    public let filename: String?

    public init(data: Data, mimeType: String, kind: MediaKind = .image, filename: String? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.kind = kind
        self.filename = filename
    }

    public static func load(from file: URL) throws -> Self {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let resource = try file.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
        guard resource.isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
        let type = resource.contentType ?? .data
        let kind: MediaKind
        if type.conforms(to: .image) {
            kind = .image
        } else if type.conforms(to: .movie) {
            kind = .video
        } else if type.conforms(to: .audio) {
            kind = .audio
        } else {
            kind = .document
        }
        return Self(
            data: try Data(contentsOf: file),
            mimeType: type.preferredMIMEType ?? "application/octet-stream",
            kind: kind,
            filename: file.lastPathComponent
        )
    }
}
