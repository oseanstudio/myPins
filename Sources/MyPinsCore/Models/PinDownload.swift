// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import UniformTypeIdentifiers

public enum PinDownload {
    public static func originals(_ media: [ArchivedMedia]) -> [ArchivedMedia] {
        media.filter { $0.kind == .video } + media.filter { $0.kind == .image }
    }

    public static func save(_ data: Data, media: ArchivedMedia, to folder: URL) throws -> URL {
        let raw = media.filename.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? ""
        let stem = String(raw.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).unicodeScalars.prefix(48))
        let base = stem.isEmpty ? "myPins-" + String(media.id.uuidString.prefix(8)) : stem
        let mime = media.mimeType.components(separatedBy: ";")[0].lowercased()
        let ext: String
        switch mime {
        case "image/jpeg": ext = "jpg"
        case "video/mp4": ext = "mp4"
        case "video/quicktime": ext = "mov"
        case "video/webm": ext = "webm"
        case "video/x-matroska": ext = "mkv"
        default:
            let type = UTType(mimeType: mime)
            ext = type?.conforms(to: media.kind == .video ? .movie : .image) == true
                ? type?.preferredFilenameExtension ?? "bin" : "bin"
        }
        for index in 1...10000 {
            let suffix = index == 1 ? "" : " \(index)"
            let url = folder.appendingPathComponent("\(base)\(suffix).\(ext)")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
