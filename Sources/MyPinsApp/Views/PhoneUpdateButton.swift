// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI

struct PhoneUpdateButton: View {
    @State private var busy = false
    @State private var message: String?

    private static var tool: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/lc-install")
    }

    var body: some View {
        if FileManager.default.isExecutableFile(atPath: Self.tool.path) {
            Button(LocalizedStringKey(busy ? "Checking and updating…" : "Update iPhone from GitHub"), systemImage: "iphone.and.arrow.forward") {
                Task { await update() }
            }
            .disabled(busy)
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
    }

    private func update() async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let release = try await AppUpdateRelease.latestMobile()
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent(AppUpdateRelease.mobileAsset)
            try await release.download(to: file)
            message = "Keep the paired iPhone nearby and unlocked while LiveContainer verifies the update."
            let tool = Self.tool
            let current = try await Task.detached {
                let process = Process()
                process.executableURL = tool
                process.arguments = ["--signed", file.path, "--bundle", "org.mypins.ios", "--sha256", release.digest,
                                     "--apply", "--no-restart", "--wait-unlock", "120"]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = output
                try process.run()
                let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                let current = log.contains(" current")
                guard process.terminationStatus == 0, current || log.contains("Verified build and original container") else {
                    throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey:
                        "Couldn’t verify the update. Unlock the paired iPhone, return to LiveContainer’s Apps tab, and try again."])
                }
                return current
            }.value
            message = current ? "iPhone is up to date." : "Verified myPins \(release.version) on iPhone."
        } catch {
            message = error.localizedDescription
        }
    }
}
