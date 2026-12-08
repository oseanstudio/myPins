// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public enum BasicClipsShortcut {
    public static let name = "myPins to BasicClips"

    public static func webURL(for pin: Clip) -> URL? {
        guard let url = URL(string: pin.url),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty, host != "clipboard.local",
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// Passes only the URL to a shortcut the user has configured on this Mac.
    public static func send(_ url: URL) async throws {
        try await send(url, using: URL(fileURLWithPath: "/usr/bin/shortcuts"))
    }

    static func send(_ url: URL, using executable: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                do {
                    try run(url, using: executable)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func run(_ url: URL, using executable: URL) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("mypins-shortcut-\(UUID())", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        let input = directory.appendingPathComponent("Link.txt")
        try url.absoluteString.write(to: input, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = executable
        process.arguments = ["run", name, "--input-path", input.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60, execute: timeout)
        process.waitUntilExit()
        timeout.cancel()
        if process.terminationReason != .exit { throw ShortcutError.interrupted }
        if process.terminationStatus != 0 { throw ShortcutError.failed }
    }

    enum ShortcutError: LocalizedError {
        case failed
        case interrupted

        var errorDescription: String? {
            switch self {
            case .failed:
                "Couldn’t run “\(BasicClipsShortcut.name)”. Check its setup in myPins Settings."
            case .interrupted:
                "Shortcuts stopped before confirming the handoff. Check BasicClips before retrying."
            }
        }
    }
}
