// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ClipStore
    @EnvironmentObject private var basicClips: BasicClipsHandoff
    let onDone: () -> Void

    @State private var syncPassphrase: String = ""
    @State private var confirmPassphrase: String = ""
    @State private var passphraseFeedback: String?
    @State private var didCopyRecoveryKey = false
    @State private var locationError: String?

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

                AppServicesSettingsView(store: store)

                GroupBox("BasicClips on iPhone") {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Default destination", value: "BasicClips")
                            .font(.caption)
                        LabeledContent("Direct web links", value: basicClips.directWebLinkStatus)
                            .font(.caption)
                        if let status = basicClips.status {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 12) {
                            if let app = basicClips.installedAppURL {
                                Button("Open BasicClips") {
                                    NSWorkspace.shared.openApplication(at: app, configuration: .init())
                                }
                                .controlSize(.small)
                            }
                            Link("BasicClips sync help", destination: URL(string: "https://github.com/oseanstudio/myPins/blob/main/docs/setup.md#basicclips-on-iphone")!)
                                .font(.caption)
                        }
                    }
                    .padding(4)
                }

                GroupBox("Vault Location") {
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
                            Button("Use Local Vault") {
                                openVault(at: nil)
                            }
                            .controlSize(.small)

                            Button("Open iCloud Vault") {
                                openVault(at: nil, locationKind: .iCloudDrive)
                            }
                            .controlSize(.small)

                            Button("Choose Folder…") {
                                chooseVaultFolder()
                            }
                            .controlSize(.small)
                        }

                        Text("Use a local vault on this Mac, or open the myPins folder in iCloud Drive to sync or recover existing pins.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let locationError {
                            Text(locationError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        Button("Reveal in Finder") {
                            if let url = store.vaultStatus?.vaultURL {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        .controlSize(.small)
                        .disabled(store.vaultStatus == nil)
                    }
                    .padding(4)
                }

                GroupBox("Vault Recovery and Sync") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("A Sync Passphrase lets you unlock this vault on another Mac. A Recovery Key also works once the vault's pins are available on that Mac.")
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
                                        didCopyRecoveryKey = true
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
                        if didCopyRecoveryKey {
                            Text("Copied Recovery Key to the clipboard.")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(4)
                }
                .disabled(!store.isUnlocked)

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
            openVault(at: url)
        }
    }

    private func openVault(at url: URL?, locationKind: VaultLocationKind? = nil) {
        do {
            try store.openVault(at: url, locationKind: locationKind)
            locationError = nil
            passphraseFeedback = nil
            syncPassphrase = ""
            confirmPassphrase = ""
            didCopyRecoveryKey = false
        } catch {
            locationError = error.localizedDescription
        }
    }
}

struct UnlockVaultView: View {
    @ObservedObject var store: ClipStore
    @State private var passphrase: String = ""
    @State private var recoveryKey: String = ""
    @State private var isRestoringKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Vault Locked", systemImage: "lock.fill")
                .font(.headline)
            Text("Unlock this vault with a myPins Sync Passphrase or Recovery Key. You can also switch vaults in Settings.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if store.vaultStatus?.hasPassphraseBackup == true {
                SecureField("Sync Passphrase", text: $passphrase)
                    .textFieldStyle(.roundedBorder)
                Button("Unlock with Passphrase") {
                    Task { _ = await store.unlockWithSyncPassphrase(passphrase) }
                }
                .buttonStyle(.borderedProminent)

                Divider()
            }

            SecureField("Base64 Recovery Key", text: $recoveryKey)
                .textFieldStyle(.roundedBorder)
            Button("Unlock with Recovery Key") {
                Task { _ = await store.unlockWithRecoveryKey(recoveryKey) }
            }
            .buttonStyle(.bordered)

            Divider()

            Button("Restore from Keychain") {
                isRestoringKey = true
                Task {
                    await store.restoreFromLegacyKeychain()
                    isRestoringKey = false
                }
            }
            .disabled(isRestoringKey)
            Text("For vaults created by an earlier version on this Mac. macOS may ask to let myPins read its saved vault key once.")
                .font(.caption)
                .foregroundStyle(.secondary)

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
