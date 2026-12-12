// SPDX-License-Identifier: AGPL-3.0-or-later

#if os(macOS)
import Foundation

public enum BasicClipsShortcut {
    public static let name = "myPins to BasicClips"
    public static let imageName = "myPins Image to BasicClips"
    public static let imageConfirmation = "mypins-image-saved"
    private static let executable = URL(fileURLWithPath: "/usr/bin/shortcuts")

    public static func webURL(for pin: Clip) -> URL? {
        guard let url = URL(string: pin.url) else { return nil }
        return webURL(url)
    }

    public static func webURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty, host != "clipboard.local",
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// BasicClips fetches the media for web links. Send file bytes for pasted images
    /// and image pins that lack a usable source link.
    public static func imagesToSend(for pin: Clip) -> [ArchivedMedia] {
        let hasWebLink = webURL(for: pin) != nil
        return pin.media.filter { $0.kind == .image && (!hasWebLink || $0.originalURL == Clip.pastedImageSource) }
    }

    /// Passes only the URL to a shortcut the user has configured on this Mac.
    public static func send(_ url: URL) async throws {
        try await send(url, using: executable)
    }

    static func send(_ url: URL, using executable: URL) async throws {
        _ = try await run(
            shortcut: name, input: Data(url.absoluteString.utf8), filename: "Link.txt",
            using: executable
        )
    }

    /// The file shortcut must confirm the save before myPins treats an image as imported.
    public static func sendImage(_ data: Data, filenameExtension: String) async throws {
        try await sendImage(data, filenameExtension: filenameExtension, using: executable)
    }

    static func sendImage(_ data: Data, filenameExtension: String, using executable: URL) async throws {
        guard !filenameExtension.isEmpty,
              filenameExtension.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw ShortcutError.invalidImageType
        }
        let output = try await run(
            shortcut: imageName, input: data, filename: "Image.\(filenameExtension)",
            using: executable, captureOutput: true
        )
        guard output.trimmingCharacters(in: .whitespacesAndNewlines) == imageConfirmation else {
            throw ShortcutError.unconfirmedImage
        }
    }

    public static func installedShortcuts() async throws -> Set<String> {
        try await installedShortcuts(using: executable)
    }

    static func installedShortcuts(using executable: URL) async throws -> Set<String> {
        let output = try await offMainThread {
            try launch(["list"], using: executable, captureOutput: true)
        }
        return Set(output.split(whereSeparator: \.isNewline).map(String.init))
    }

    private static func offMainThread(
        _ work: @escaping @Sendable () throws -> String
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }

    private static func run(
        shortcut: String, input: Data, filename: String, using executable: URL, captureOutput: Bool = false
    ) async throws -> String {
        try await offMainThread {
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent("mypins-shortcut-\(UUID())", isDirectory: true)
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            defer { try? files.removeItem(at: directory) }

            let file = directory.appendingPathComponent(filename)
            try input.write(to: file, options: .atomic)
            var arguments = ["run", shortcut, "--input-path", file.path]
            if captureOutput { arguments += ["--output-type", "public.utf8-plain-text"] }
            return try launch(arguments, using: executable, captureOutput: captureOutput)
        }
    }

    private static func launch(_ arguments: [String], using executable: URL, captureOutput: Bool) throws -> String {
        let output = captureOutput ? Pipe() : nil
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output.map { $0 as Any } ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60, execute: timeout)
        let bytes = output?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        process.waitUntilExit()
        timeout.cancel()
        if process.terminationReason != .exit { throw ShortcutError.interrupted }
        if process.terminationStatus != 0 { throw ShortcutError.failed }
        return String(decoding: bytes, as: UTF8.self)
    }

    public enum ShortcutError: LocalizedError {
        case failed
        case interrupted
        case invalidImageType
        case unconfirmedImage

        public var errorDescription: String? {
            switch self {
            case .failed:
                "The BasicClips shortcut failed. Check its setup in myPins Settings."
            case .interrupted:
                "Shortcuts stopped before confirming the handoff. Check BasicClips before retrying."
            case .invalidImageType:
                "This image’s file type could not be identified."
            case .unconfirmedImage:
                "The image shortcut finished without confirming a save. Check BasicClips before sharing it again."
            }
        }
    }
}
#endif
