// SPDX-License-Identifier: AGPL-3.0-or-later
import LocalAuthentication
import MyPinsCore
import SwiftUI

struct SendPinsButton: View {
    @ObservedObject var store: ClipStore
    @State private var sending = false
    @State private var status: String?

    private static let tool = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/mypins-transfer")

    var body: some View {
        if FileManager.default.isExecutableFile(atPath: Self.tool.path) {
            Button(sending ? "Sending…" : "Send Pins to iPhone", systemImage: "iphone.and.arrow.forward") {
                Task { await send() }
            }
            .disabled(sending || !store.isUnlocked || store.isBusy)
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
        }
    }

    private func run(_ mode: String, in directory: URL) async throws {
        let tool = Self.tool
        try await Task.detached {
            let process = Process()
            process.executableURL = tool
            process.arguments = [mode, directory.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                    "Keep myPins open on your unlocked, paired iPhone and try again."])
            }
        }.value
    }

    private func send() async {
        guard !sending, let folder = store.vaultStatus?.vaultURL else { return }
        sending = true
        defer { sending = false }
        status = "Looking for myPins on your iPhone…"
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            try await run("request", in: dir)
            guard let request = try await DeviceRequest.pending(in: dir).first else { throw CocoaError(.fileReadUnknown) }
            let authorized = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: "Send an encrypted copy of your pins to the paired iPhone (\(request.fingerprint)).")
            guard authorized, store.vaultStatus?.vaultURL == folder,
                  let archive = try await store.basicClipsArchive() else { throw EncryptedVaultError.vaultLocked }
            status = "Sending available pins…"
            let complete = try await archive.vault.makePhoneSnapshot(for: request, in: dir)
            guard store.isUnlocked, store.vaultStatus?.vaultURL == folder else { throw EncryptedVaultError.vaultLocked }
            try await run("send", in: dir)
            status = complete ? "Sent. Keep myPins open on iPhone to finish saving."
                : "Sent available pins. Send again later to add files still in iCloud."
        } catch { status = error.localizedDescription }
    }
}
