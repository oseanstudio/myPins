// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ClipStore
    let onDone: () -> Void

    @State private var syncPassphrase: String = ""
    @State private var confirmPassphrase: String = ""
    @State private var passphraseFeedback: String?
    @State private var recoveryKeyPreview: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("myPins Settings")
                        .font(.headline)
                    Spacer()
                    Button("Done", action: onDone)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }

                GroupBox("iCloud Drive E2EE Vault") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let status = store.vaultStatus {
                            LabeledContent("Mode", value: status.locationKind.rawValue)
                                .font(.caption)
                            Text(status.vaultURL.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        HStack(spacing: 8) {
                            Button("Choose Folder…") {
                                chooseVaultFolder()
                            }
                            .controlSize(.small)

                            Button("Use Default iCloud") {
                                try? store.openVault(at: nil)
                            }
                            .controlSize(.small)

                            Button("Reveal in Finder") {
                                if let url = store.vaultStatus?.vaultURL {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(4)
                }

                GroupBox("Cross-Mac E2EE Sync Key") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Every post & image is AES-256-GCM encrypted before touching iCloud Drive. Set a Sync Passphrase so your other Macs can unwrap the vault key, or copy your Recovery Key.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        SecureField("New Sync Passphrase", text: $syncPassphrase)
                            .textFieldStyle(.roundedBorder)
                        SecureField("Confirm Passphrase", text: $confirmPassphrase)
                            .textFieldStyle(.roundedBorder)

                        HStack(spacing: 8) {
                            Button("Set Sync Passphrase") {
                                guard !syncPassphrase.isEmpty, syncPassphrase == confirmPassphrase else {
                                    passphraseFeedback = "Passphrases must match and not be empty."
                                    return
                                }
                                Task {
                                    let ok = await store.setSyncPassphrase(syncPassphrase)
                                    passphraseFeedback = ok ? "Sync passphrase saved to vault-meta.json." : store.lastError
                                    if ok {
                                        syncPassphrase = ""
                                        confirmPassphrase = ""
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("Copy Recovery Key") {
                                Task {
                                    if let key = await store.exportRecoveryKey() {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(key, forType: .string)
                                        recoveryKeyPreview = String(key.prefix(12)) + "…"
                                    }
                                }
                            }
                            .controlSize(.small)
                        }

                        if let passphraseFeedback {
                            Text(passphraseFeedback)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let recoveryKeyPreview {
                            Text("Copied 256-bit Recovery Key (\(recoveryKeyPreview)) to clipboard.")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(4)
                }

                GroupBox("Browsing") {
                    Picker("Browse order", selection: Binding(
                        get: { store.preferences.sortMode },
                        set: { store.setSortMode($0) }
                    )) {
                        ForEach(SortMode.browseModes) { mode in
                            Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .padding(4)
                }

                GroupBox("Extractor & Media Archiving") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(
                            "Use public post APIs (Bluesky, Mastodon, Reddit, YouTube, FxTwitter)",
                            isOn: Binding(
                                get: { store.preferences.enablePlatformAPIFallbacks },
                                set: {
                                    store.preferences.enablePlatformAPIFallbacks = $0
                                    store.savePreferences()
                                }
                            )
                        )
                        .font(.caption)

                        Stepper(
                            "Max images per post: \(store.preferences.maxImagesPerPost)",
                            value: Binding(
                                get: { store.preferences.maxImagesPerPost },
                                set: {
                                    store.preferences.maxImagesPerPost = $0
                                    store.savePreferences()
                                }
                            ),
                            in: 1...30
                        )
                        .font(.caption)
                    }
                    .padding(4)
                }

                HStack {
                    Text("myPins • AGPL-3.0-or-later • Shortcut: ⌘⇧P")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit myPins", role: .destructive) {
                        NSApp.terminate(nil)
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)
        }
    }

    private func chooseVaultFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use Vault Folder"
        if panel.runModal() == .OK, let url = panel.url {
            try? store.openVault(at: url, locationKind: .customFolder)
        }
    }
}

struct UnlockVaultView: View {
    @ObservedObject var store: ClipStore
    @State private var passphrase: String = ""
    @State private var recoveryKey: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Vault Locked", systemImage: "lock.fill")
                .font(.headline)
            Text("This encrypted iCloud vault was created on another device. Enter your Sync Passphrase or 256-bit Recovery Key to decrypt.")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("Sync Passphrase", text: $passphrase)
                .textFieldStyle(.roundedBorder)
            Button("Unlock with Passphrase") {
                Task { _ = await store.unlockWithSyncPassphrase(passphrase) }
            }
            .buttonStyle(.borderedProminent)

            Divider()

            SecureField("Base64 Recovery Key", text: $recoveryKey)
                .textFieldStyle(.roundedBorder)
            Button("Unlock with Recovery Key") {
                Task { _ = await store.unlockWithRecoveryKey(recoveryKey) }
            }
            .buttonStyle(.bordered)

            if let error = store.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Spacer()
        }
        .padding(16)
    }
}
