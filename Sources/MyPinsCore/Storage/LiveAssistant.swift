// SPDX-License-Identifier: AGPL-3.0-or-later
#if os(macOS)
import Foundation
import Combine
import Darwin
import ImageIO
import UniformTypeIdentifiers

// The socket name and the bearer secret are independent. No pin contents,
// credentials or requests are persisted by the transport.
enum LocalBridge {
    enum Failure: Error { case unavailable }
    static func socketPath(_ name: UUID) -> String { "/tmp/mypins-" + name.uuidString + ".sock" }
    static func socket(_ name: UUID, server: Bool) throws -> Int32 {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.unavailable }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(size)
        let path = socketPath(name)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            bytes.copyBytes(from: path.utf8CString.map { UInt8(bitPattern: $0) })
        }
        configure(descriptor)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                server ? Darwin.bind(descriptor, ptr, size) : Darwin.connect(descriptor, ptr, size)
            }
        }
        guard result == 0 else { close(descriptor); throw Failure.unavailable }
        if server {
            guard chmod(path, 0o600) == 0, listen(descriptor, 8) == 0,
                  fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else {
                close(descriptor); unlink(path); throw Failure.unavailable
            }
        } else if !sameUser(descriptor) {
            close(descriptor); throw Failure.unavailable
        }
        return descriptor
    }

    static func sameUser(_ fd: Int32) -> Bool {
        var user: uid_t = 0, group: gid_t = 0
        return getpeereid(fd, &user, &group) == 0 && user == geteuid()
    }

    static func configure(_ fd: Int32) {
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            _ = setsockopt(fd, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    static func send(_ bytes: Data, to fd: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                guard n > 0 else { throw Failure.unavailable }
                offset += n
            }
        }
        _ = shutdown(fd, SHUT_WR)
    }

    static func read(_ fd: Int32, limit: Int = 4_194_304) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = Darwin.read(fd, &buffer, 16384)
            if count == 0 { return result }
            guard count > 0, result.count + count <= limit else { throw Failure.unavailable }
            result.append(contentsOf: buffer.prefix(count))
        }
    }

    struct Request: Codable {
        let secret: UUID
        let tool: String
        let arguments: Data
    }
    struct Reply: Codable {
        let data: Data?
        let error: String?
    }
}

@MainActor public final class LiveAssistant: ObservableObject {
    @Published public private(set) var expires: Date?
    public private(set) var credential: String?
    @Published public private(set) var importFolder: URL?
    private var directory: FileHandle?

    public func allowImports(from url: URL?) throws {
        directory = nil
        importFolder = nil
        guard let url else { return }
        guard expires != nil, url.isFileURL else { throw NoteIssue.unavailable }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        directory = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        importFolder = url
    }

    func attachment(named name: String) async throws -> PinAttachment {
        guard let directory, !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
              !name.contains("\0"), name.utf8.count <= 255 else { throw CocoaError(.fileReadNoPermission) }
        let item = try await Task.detached(priority: .utility) {
            let fd = openat(directory.fileDescriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
                  info.st_size > 0, let data = try handle.readToEnd(), data.count == info.st_size
                else { throw CocoaError(.fileReadUnknown) }
            let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
            let kind: MediaKind = type.conforms(to: .image) ? .image :
                type.conforms(to: .movie) ? .video : type.conforms(to: .audio) ? .audio : .document
            return PinAttachment(data: data, mimeType: type.preferredMIMEType ?? "application/octet-stream",
                                 kind: kind, filename: name)
        }.value
        guard self.directory === directory else { throw NoteIssue.unavailable }
        return item
    }

    private var secret: UUID?
    private var socketID: UUID?
    private var listener: DispatchSourceRead?
    private var expiry: Task<Void,Never>?
    public var reveal: ((Clip) -> Bool)?
    public var showGallery: (() -> Bool)?
    private weak var store: ClipStore?
    private var processing = false
    var edits = Set<UUID>()

    public func stop() {
        directory = nil
        importFolder = nil
        if let socketID { unlink(LocalBridge.socketPath(socketID)) }
        socketID = nil
        listener?.cancel()
        listener = nil
        expiry?.cancel()
        expiry = nil
        secret = nil
        credential = nil
        store = nil
        edits = []
        expires = nil
    }

    public func start(_ store: ClipStore) throws {
        stop()
        guard store.isUnlocked else { throw NoteIssue.unavailable }
        let id = UUID(), token = UUID()
        let fd = try LocalBridge.socket(id, server: true)
        let queue = DispatchQueue(label: "org.mypins.live")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        socketID = id
        source.setCancelHandler { @Sendable in close(fd) }
        source.setEventHandler { @Sendable [weak self] in
            let connection = accept(fd, nil, nil)
            guard connection >= 0 else { return }
            guard LocalBridge.sameUser(connection), fcntl(connection, F_SETFL, 0) != -1 else {
                close(connection); return
            }
            LocalBridge.configure(connection)
            guard let bytes = try? LocalBridge.read(connection, limit: 2_000_000),
                  let request = try? JSONDecoder().decode(LocalBridge.Request.self, from: bytes),
                  request.secret == token else { close(connection); return }
            Task { @MainActor [weak self] in
                let reply = await self?.respond(request)
                DispatchQueue.global(qos: .userInitiated).async { @Sendable in
                    defer { close(connection) }
                    guard let reply, let data = try? JSONEncoder().encode(reply) else { return }
                    try? LocalBridge.send(data, to: connection)
                }
            }
        }
        self.store = store
        secret = token
        credential = id.uuidString + "." + token.uuidString
        expires = Date().addingTimeInterval(900)
        listener = source
        source.resume()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(900))
            if !Task.isCancelled, self?.secret == token { self?.stop() }
        }
    }

    private func respond(_ request: LocalBridge.Request) async -> LocalBridge.Reply {
        guard !processing, let store, request.secret == secret, store.isUnlocked,
              let expires, expires > Date() else { return .init(data: nil, error: "Session unavailable or busy.") }
        processing = true
        defer { processing = false }
        do {
            let data = try await store.assistantCall(request.tool, arguments: request.arguments, token: request.secret)
            guard authorized(request.secret), data.count <= 2_900_000 else { throw NoteIssue.unavailable }
            return .init(data: data, error: nil)
        } catch {
            return .init(data: nil, error: (error as? LiveIssue)?.errorDescription ?? "Operation failed. Refresh the library and check the session.")
        }
    }

    func authorized(_ token: UUID) -> Bool {
        secret == token && (expires ?? .distantPast) > Date() && store?.isUnlocked == true
    }

    nonisolated public static func call(credential: String, tool: String, arguments: Data) throws -> Data {
        let parts = credential.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let name = UUID(uuidString: String(parts[0])),
              let secret = UUID(uuidString: String(parts[1])), arguments.count <= 1_400_000 else {
            throw LocalBridge.Failure.unavailable
        }
        let fd = try LocalBridge.socket(name, server: false)
        defer { close(fd) }
        let request = LocalBridge.Request(secret: secret, tool: tool, arguments: arguments)
        try LocalBridge.send(JSONEncoder().encode(request), to: fd)
        let reply = try JSONDecoder().decode(LocalBridge.Reply.self, from: LocalBridge.read(fd))
        guard let data = reply.data else { throw LiveIssue.message(reply.error ?? "Session unavailable.") }
        return data
    }
}

enum LiveImagePreview {
    static func jpeg(_ bytes: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 768
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= 1_000_000 else { return nil }
        return Data(referencing: output)
    }
}

struct LiveArguments: Decodable {
    let id: UUID?
    let ids: [UUID]?
    let title, body, context, notes, author, find, replacement, query, folder, parent, name, tag: String?
    let tags, collections, sourceLinks, files: [String]?
    let favorite: Bool?
    let offset, turns, index: Int?
    let zoom, ratio, x, y: Double?

    func validate() throws {
        func valid(_ name: String) -> Bool {
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 256 &&
                name.rangeOfCharacter(from: .controlCharacters) == nil
        }
        func path(_ name: String) -> Bool {
            name.utf8.count <= 256 && name.components(separatedBy: "/").allSatisfy(valid)
        }
        guard [title, author, query].compactMap({ $0 }).allSatisfy({ $0.utf8.count <= 4096 }),
              [tag,name].compactMap({ $0 }).allSatisfy(valid),
              folder.map(path) ?? true, parent.map({ $0.isEmpty || path($0) }) ?? true,
              (tags ?? []).count <= 100, (tags ?? []).allSatisfy(valid),
              (collections ?? []).count <= 100, (collections ?? []).allSatisfy(path),
              (sourceLinks ?? []).count <= 100, (sourceLinks ?? []).allSatisfy({ text in
                  guard text.utf8.count <= 16384, let url = URL(string: text) else { return false }
                  return ["https","http"].contains(url.scheme?.lowercased() ?? "") &&
                      url.host != nil && url.user == nil && url.password == nil
              }) else { throw LiveIssue.message("Invalid name, folder or source link.") }
    }

    static func fields(_ pin: Clip, full: Bool) -> [String:Any] {
        var fields: [String:Any] = ["id":pin.id.uuidString, "title": String(pin.displayTitle.prefix(1024)),
            "url":pin.url, "tags":pin.tags, "collections":pin.paths, "favorite":pin.isFavorite,
            "author":pin.uploaderDisplayName ?? "", "isNote":pin.url == Clip.clipboardTextURL]
        if full {
            fields["title"] = pin.title
            fields["body"] = pin.postText
            fields["notes"] = pin.notes
            fields["context"] = pin.context ?? ""
            fields["sourceLinks"] = pin.sourceLinks ?? []
            fields["attachments"] = pin.media.map(\.mimeType)
            fields["editedImages"] = pin.media.indices.filter { pin.imageOriginals?[pin.media[$0].id.uuidString] != nil }
        }
        return fields
    }

    func apply(_ tool: String, to pin: inout Clip) throws {
        let invalid = LiveIssue.message("Specify an editable field and a compatible pin.")
        switch tool {
        case "update_note", "replace_note_text":
            var note = LibraryNote(pin)
            if tool == "replace_note_text" {
                guard let find, !find.isEmpty, let replacement,
                      let range = note.body.range(of: find, options: .literal),
                      note.body[range.upperBound...].range(of: find, options: .literal) == nil else {
                    throw LiveIssue.message("The text must occur exactly once.")
                }
                note.body.replaceSubrange(range, with: replacement)
            } else {
                guard body != nil || title != nil else { throw invalid }
                if let body { note.body = body }
                if let title { note.title = title }
            }
            try note.apply(to: &pin)
        case "update_pins":
            guard title != nil || notes != nil || context != nil || author != nil || favorite != nil ||
                  tags != nil || collections != nil || sourceLinks != nil else { throw invalid }
            if let title { pin.title = title }
            if let notes { pin.notes = notes }
            if let context { pin.context = context.isEmpty ? nil : context }
            if let author { pin.uploaderDisplayName = author.isEmpty ? nil : author }
            if let favorite { pin.isFavorite = favorite }
            if let tags { pin.tags = unique(tags) }
            if let sourceLinks { pin.sourceLinks = sourceLinks.isEmpty ? nil : unique(sourceLinks) }
            if let collections {
                let names = unique(collections)
                pin.folder = names.first
                pin.additionalFolders = names.count < 2 ? nil : Array(names.dropFirst())
            }
        default: throw invalid
        }
    }

    private func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

enum LiveIssue: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}
#endif
