// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppUpdater: ObservableObject {
    private static let lastCheckKey = "LastGitHubUpdateCheck"
    private static let automaticChecksKey = "AutomaticallyChecksForUpdates"
    private static let interval: TimeInterval = 24 * 60 * 60

    @Published var automaticallyChecks: Bool {
        didSet { UserDefaults.standard.set(automaticallyChecks, forKey: Self.automaticChecksKey) }
    }
    @Published private(set) var available: AppUpdateRelease?
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?

    let currentVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
    private var lastCheck: Date?
    private var checkLoop: Task<Void, Never>?
    private var exitLock: FileHandle?

    init() {
        let defaults = UserDefaults.standard
        automaticallyChecks = defaults.object(forKey: Self.automaticChecksKey) as? Bool ?? true
        lastCheck = defaults.object(forKey: Self.lastCheckKey) as? Date
    }

    func start() {
        guard AppUpdateInstaller.installedApp != nil else { return }
        message = AppUpdateInstaller.previousFailure()
        checkLoop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await self?.checkAutomatically()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    private func checkAutomatically() async {
        guard automaticallyChecks,
              lastCheck.map({ (0..<Self.interval).contains(Date().timeIntervalSince($0)) }) != true else { return }
        await check(showStatus: false)
    }

    func check(showStatus: Bool = true) async {
        guard !isBusy, let currentVersion else { return }
        isBusy = true
        defer { isBusy = false }
        if showStatus { message = "Checking GitHub for updates…" }
        let now = Date()
        lastCheck = now
        do {
            available = try await AppUpdateRelease.latest(newerThan: currentVersion)
            UserDefaults.standard.set(available == nil ? now : nil, forKey: Self.lastCheckKey)
            if showStatus {
                message = available == nil ? "You’re running the latest release." : nil
            }
        } catch {
            if showStatus { message = "Could not check for updates. \(error.localizedDescription)" }
        }
    }

    func downloadUpdate() async {
        guard !isBusy, let available else { return }
        isBusy = true
        defer { isBusy = false }

        let panel = NSSavePanel()
        panel.title = "Save myPins Update"
        panel.prompt = "Download"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.allowedContentTypes = [.diskImage]
        panel.nameFieldStringValue = "myPins-\(available.version).dmg"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let replacingExisting = FileManager.default.fileExists(atPath: destination.path)
        message = "Downloading and verifying myPins \(available.version)…"
        do {
            try await available.download(to: destination, replacingExisting: replacingExisting)
            message = "Saved \(destination.lastPathComponent) to \(destination.deletingLastPathComponent().lastPathComponent)."
        } catch {
            message = "Could not download the update. \(error.localizedDescription)"
        }
    }

    func install(whileIdle store: ClipStore) async {
        guard !isBusy, !store.isBusy, let available, let currentVersion else { return }
        guard let target = AppUpdateInstaller.installedApp else {
            message = InstallerError.installLocation.localizedDescription
            return
        }
        isBusy = true
        defer { isBusy = false }
        message = "Downloading and verifying myPins \(available.version)…"
        do {
            let installer = try await AppUpdateInstaller.prepare(available, replacing: target, version: currentVersion)
            do {
                guard !store.isBusy else {
                    throw InstallerError.command("Wait for myPins to finish saving before installing the update.")
                }
                exitLock = try installer.launchHelper()
            } catch {
                installer.discard()
                throw error
            }
            NSApp.terminate(nil)
        } catch {
            message = "Could not install the update. \(error.localizedDescription)"
        }
    }
}
