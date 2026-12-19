// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import LocalAuthentication
import MyPinsCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: ClipStore
    @EnvironmentObject private var basicClips: BasicClipsHandoff

    @State private var syncPassphrase = ""
    @State private var confirmPassphrase = ""
    @State private var passphraseFeedback: String?
    @State private var recoveryFeedback: String?
    @State private var touchIDError: String?
    @State private var isAuthenticating = false
    @State private var locationError: String?
    @State private var iPhoneFeedback: String?
    @State private var iPhoneSetupCode: String?
    @State private var requests: [DeviceRequest] = []

    var body: some View {
        Form {
            AppServicesSettingsView()
            iPhoneSyncSection
            basicClipsSection
            vaultSection
            Section("Advanced") {
                DisclosureGroup("Library and Capture") {
                    libraryOptions
                }
            }
        }
        .formStyle(.grouped)
    }

    private var iPhoneSyncSection: some View {
        Section("myPins on iPhone") {
            Text("Keep this encrypted library in iCloud Drive and open it on your iPhone.")
                .font(.callout)
                .foregroundStyle(.secondary)
            SendPinsButton(store: store)
            PhoneUpdateButton()
            ForEach(requests) { request in
                Button("Approve Device " + request.fingerprint, systemImage: "checkmark.icloud") {
                    approve(request)
                }
                .disabled(!store.isUnlocked || isAuthenticating)
            }
            if !requests.isEmpty {
                Text("Approve only if the identifier matches your iPhone or iPad. This grants access to all pins.")
            }
            Button("Copy iPhone Setup Code…", systemImage: "iphone.and.arrow.forward", action: setUpIPhone)
                .disabled(!store.isUnlocked || store.isBusy || isAuthenticating)
            if let iPhoneFeedback {
                Text(iPhoneFeedback)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let iPhoneSetupCode {
                DisclosureGroup("Show Setup Code") {
                    Text(iPhoneSetupCode)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .task(id: store.vaultStatus?.vaultURL) {
            requests = []
            guard let status = store.vaultStatus, status.locationKind == .iCloudDrive else { return }
            while !Task.isCancelled {
                let found = (try? await DeviceRequest.pending(in: status.vaultURL)) ?? []
                if Task.isCancelled { return }
                requests = found
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private func approve(_ request: DeviceRequest) {
        guard let folder = store.vaultStatus?.vaultURL else { return }
        isAuthenticating = true
        Task {
            defer { isAuthenticating = false }
            do {
                let context = LAContext()
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication,
                      localizedReason: "Allow device " + request.fingerprint + " to access all your pins."),
                      store.isUnlocked, store.vaultStatus?.vaultURL == folder else { return }
                let code = try await store.prepareIPhoneSync()
                guard store.vaultStatus?.vaultURL == folder else { return }
                try await request.approve(code)
                requests.removeAll { $0.id == request.id }
                iPhoneFeedback = "Approved. Keep myPins open on your device while iCloud syncs."
            } catch { iPhoneFeedback = error.localizedDescription }
        }
    }

    private var basicClipsSection: some View {
        Section("BasicClips on iPhone") {
            LabeledContent("Direct Web Links", value: basicClips.directWebLinkStatus)
            DisclosureGroup("Sync Details") {
                if let status = basicClips.status {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    if let app = basicClips.installedAppURL {
                        Button("Open BasicClips") {
                            NSWorkspace.shared.openApplication(at: app, configuration: .init())
                        }
                    }
                    Spacer()
                    Link("Sync Help", destination: URL(string: "https://github.com/oseanstudio/myPins/blob/main/docs/setup.md#basicclips-on-iphone")!)
                }
            }
        }
    }

    private var vaultSection: some View {
        Section("Vault") {
            if let status = store.vaultStatus {
                LabeledContent("Location", value: status.locationKind.rawValue)
                if status.hasTouchIDKey {
                    Button("Remember on This Mac", systemImage: "lock.open") {
                        Task {
                            await store.rememberOnMac()
                            touchIDError = store.lastError
                        }
                    }
                    .disabled(!store.isUnlocked)
                } else if store.canEnableTouchID {
                    Button("Require Touch ID at Launch…", systemImage: "touchid", action: enableTouchID)
                }
                if status.unlocksAutomatically {
                    LabeledContent("Unlock", value: "Automatically on this Mac")
                }
            }
            if let touchIDError {
                Text(touchIDError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if store.vaultStatus?.locationKind != .iCloudDrive {
                Button("Open iCloud Vault") { openVault(at: nil, locationKind: .iCloudDrive) }
            }
            if let locationError {
                Text(locationError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            DisclosureGroup("Vault Options") {
                if let url = store.vaultStatus?.vaultURL {
                    Text(url.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("Use Local Vault") { openVault(at: nil) }
                    Button("Choose Folder…", action: chooseVaultFolder)
                    Button("Reveal in Finder") {
                        if let url = store.vaultStatus?.vaultURL {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    .disabled(store.vaultStatus == nil)
                }
                .controlSize(.small)

                vaultRecoveryOptions
            }
        }
        .disabled(store.isBusy || isAuthenticating)
    }

    private var vaultRecoveryOptions: some View {
        Group {
            Button("Copy Recovery Key…", systemImage: "touchid", action: copyRecoveryKey)
            if let recoveryFeedback {
                Text(recoveryFeedback)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup("myPins Sync Passphrase") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Create a separate passphrase to unlock this vault on another Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    SecureField("New myPins passphrase", text: $syncPassphrase)
                    SecureField("Confirm passphrase", text: $confirmPassphrase)
                    Button("Save Sync Passphrase", action: saveSyncPassphrase)
                        .disabled(syncPassphrase.isEmpty || syncPassphrase != confirmPassphrase)
                    if let passphraseFeedback {
                        Text(passphraseFeedback)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.vertical, 6)
            }
        }
        .disabled(!store.isUnlocked)
    }

    @ViewBuilder private var libraryOptions: some View {
        Picker("Browse Order", selection: Binding(
            get: { store.preferences.sortMode },
            set: { store.setSortMode($0) }
        )) {
            ForEach(SortMode.browseModes) { mode in
                Label(mode.title, systemImage: mode.systemImage).tag(mode)
            }
        }
        Text(store.preferences.sortMode.explanation)
            .font(.callout)
            .foregroundStyle(.secondary)
        Toggle("Use Public Post APIs", isOn: Binding(
            get: { store.preferences.enablePlatformAPIFallbacks },
            set: {
                store.preferences.enablePlatformAPIFallbacks = $0
                store.savePreferences()
            }
        ))
        .help("Fetch public posts from supported services such as Bluesky, Mastodon, Reddit, YouTube, and X.")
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
            recoveryFeedback = nil
            touchIDError = nil
        } catch {
            locationError = error.localizedDescription
        }
    }

    private func saveSyncPassphrase() {
        let passphrase = syncPassphrase
        Task {
            if await store.setSyncPassphrase(passphrase) {
                passphraseFeedback = "Sync passphrase saved."
                syncPassphrase = ""
                confirmPassphrase = ""
            } else {
                passphraseFeedback = store.lastError
            }
        }
    }

    private func enableTouchID() {
        touchIDError = nil
        Task {
            if !(await store.enableTouchID()) {
                touchIDError = store.lastError
            }
        }
    }

    private func setUpIPhone() {
        isAuthenticating = true
        iPhoneFeedback = nil
        iPhoneSetupCode = nil
        Task {
            defer { isAuthenticating = false }
            do {
                let context = LAContext()
                let url = store.vaultStatus?.vaultURL
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Connect this myPins library to your iPhone."),
                      store.vaultStatus?.vaultURL == url else { return }
                let code = try await store.prepareIPhoneSync()
                iPhoneSetupCode = code
                let copied = copySecret(code)
                iPhoneFeedback = copied
                    ? "Code copied. In myPins on your iPhone, choose iCloud Drive → myPins, then paste the code."
                    : "The iCloud library is ready. Try copying the setup code again."
            } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
                return
            } catch {
                iPhoneFeedback = error.localizedDescription
            }
        }
    }

    private func copyRecoveryKey() {
        isAuthenticating = true
        recoveryFeedback = nil
        let vaultURL = store.vaultStatus?.vaultURL
        Task {
            defer { isAuthenticating = false }
            do {
                let context = LAContext()
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Copy your vault recovery key."),
                      store.vaultStatus?.vaultURL == vaultURL, let key = await store.exportRecoveryKey() else { return }
                if copySecret(key) {
                    recoveryFeedback = "Recovery key copied."
                }
            } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
                return
            } catch {
                recoveryFeedback = error.localizedDescription
            }
        }
    }

    private func copySecret(_ value: String) -> Bool {
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([item])
    }
}

struct UnlockVaultView: View {
    @ObservedObject var store: ClipStore
    @State private var passphrase = ""
    @State private var recoveryKey = ""
    @State private var showRecoveryKey = false
    @State private var isUnlocking = false
    @State private var remember: Bool?

    private var hasSyncPassphrase: Bool { store.vaultStatus?.hasPassphraseBackup == true }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Vault Locked")
                    .font(.title2.weight(.semibold))
                if store.vaultStatus?.hasTouchIDKey == true {
                    Toggle("Remember on this Mac", isOn: Binding(
                        get: { remember ?? store.vaultStatus?.suggestRemembering ?? true },
                        set: { remember = $0 }
                    ))
                        .toggleStyle(.checkbox)
                    Button("Unlock with Touch ID", systemImage: "touchid") {
                        unlock { await store.unlockWithTouchID(remember: remember ?? store.vaultStatus?.suggestRemembering ?? true) }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Text("If an older version saved this vault’s key on this Mac, myPins can recover it. macOS may ask for one-time Keychain access.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Recover from This Mac", systemImage: "key") {
                        unlock { await store.restoreFromThisMac() }
                    }
                    .buttonStyle(.borderedProminent)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if hasSyncPassphrase {
                        SecureField("myPins Sync Passphrase", text: $passphrase)
                        Button("Unlock with Sync Passphrase") {
                            unlock { _ = await store.unlockWithSyncPassphrase(passphrase) }
                        }
                        .disabled(passphrase.isEmpty)
                    }
                    DisclosureGroup("Use a Recovery Key", isExpanded: $showRecoveryKey) {
                        VStack(alignment: .leading, spacing: 8) {
                            SecureField("myPins Recovery Key", text: $recoveryKey)
                            Button("Unlock with Recovery Key") {
                                unlock { _ = await store.unlockWithRecoveryKey(recoveryKey) }
                            }
                            .disabled(recoveryKey.isEmpty)
                        }
                        .padding(.top, 6)
                    }
                }
                .textFieldStyle(.roundedBorder)

                if let error = store.lastError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                if isUnlocking { ProgressView().controlSize(.small) }
            }
            .disabled(isUnlocking)
            .frame(maxWidth: 320)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func unlock(_ action: @escaping () async -> Void) {
        isUnlocking = true
        Task {
            defer { isUnlocking = false }
            await action()
        }
    }
}
