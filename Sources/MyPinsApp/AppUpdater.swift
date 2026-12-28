// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

@MainActor
final class AppUpdater: ObservableObject {
    private static let lastCheckKey = "LastGitHubUpdateCheck"
    private static let betaUpdatesKey = "IncludeBetaUpdates"
    private static let interval: TimeInterval = 24 * 60 * 60

    @Published private(set) var available: AppUpdateRelease?
    @Published private(set) var isBusy = false
    @Published private(set) var failure: String?
    @Published private(set) var isCurrent = false
    @Published private(set) var installing = false
    @Published private(set) var rollbackError: String?
    @Published private(set) var includesBeta = UserDefaults.standard.bool(forKey: AppUpdater.betaUpdatesKey)

    var supportsRollback: Bool {
        guard AppUpdateInstaller.installedApp != nil, let currentVersion else { return false }
        return currentVersion > AppUpdateRelease.minimumRollbackVersion
    }

    func checkPreviousRelease(requiresCanvasGroups: Bool) async -> AppUpdateRelease? {
        guard !isBusy, supportsRollback, let currentVersion else { return nil }
        isBusy = true
        rollbackError = nil
        defer { isBusy = false }
        do {
            let minimum = requiresCanvasGroups
                ? AppUpdateRelease.minimumGroupedCanvasRollbackVersion : AppUpdateRelease.minimumRollbackVersion
            let release = try await AppUpdateRelease.previous(before: currentVersion, minimum: minimum)
            if release == nil { rollbackError = AppLanguage.text("No compatible previous release available.") }
            return release
        } catch {
            rollbackError = error.localizedDescription
            return nil
        }
    }

    var buttonTitle: String { AppLanguage.text(buttonKey) }
    private var buttonKey: String {
        if installing { return "Updating…" }
        if isBusy { return "Checking…" }
        if failure != nil { return available == nil ? "Retry Check" : "Retry Update" }
        if available != nil { return "Update" }
        return isCurrent ? "Up to Date" : "Check for Updates"
    }

    let currentVersion = Bundle.main.infoDictionary.flatMap(AppVersion.packaged)
    private var lastCheck: Date?
    private var checkLoop: Task<Void, Never>?
    private var exitLock: FileHandle?

    init() {
        lastCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
    }

    func start() {
        guard AppUpdateInstaller.installedApp != nil else { return }
        failure = AppUpdateInstaller.previousFailure()
        checkLoop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await self?.checkAutomatically()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    private func checkAutomatically() async {
        guard lastCheck.map({ (0..<Self.interval).contains(Date().timeIntervalSince($0)) }) != true else { return }
        await check(showStatus: false)
    }

    func setIncludesBeta(_ value: Bool) async {
        guard !isBusy, includesBeta != value else { return }
        includesBeta = value
        UserDefaults.standard.set(value, forKey: Self.betaUpdatesKey)
        UserDefaults.standard.removeObject(forKey: Self.lastCheckKey)
        lastCheck = nil
        available = nil
        isCurrent = false
        await check()
    }

    func check(showStatus: Bool = true) async {
        guard !isBusy, let currentVersion else { return }
        isBusy = true
        defer { isBusy = false }
        if showStatus { failure = nil }
        let now = Date()
        lastCheck = now
        do {
            available = try await AppUpdateRelease.latest(newerThan: currentVersion, includeBeta: includesBeta)
            UserDefaults.standard.set(available == nil ? now : nil, forKey: Self.lastCheckKey)
            if showStatus || available != nil { failure = nil }
            isCurrent = available == nil && (showStatus || isCurrent)
        } catch {
            if showStatus { failure = "Could not check for updates. \(error.localizedDescription)" }
        }
    }

    func install(whileIdle store: ClipStore, draft: PinCaptureDraft) async {
        guard let available else { return }
        await install(available, rollback: false, whileIdle: store, draft: draft)
    }

    func rollBack(to release: AppUpdateRelease, whileIdle store: ClipStore, draft: PinCaptureDraft) async {
        guard supportsRollback, !release.version.isBeta else { return }
        if store.hasSyncedCanvasGroups && release.version < AppUpdateRelease.minimumGroupedCanvasRollbackVersion {
            rollbackError = AppLanguage.text("No compatible previous release available.")
            return
        }
        await install(release, rollback: true, whileIdle: store, draft: draft)
    }

    private func install(_ release: AppUpdateRelease, rollback: Bool, whileIdle store: ClipStore, draft: PinCaptureDraft) async {
        guard !isBusy, !store.isBusy, !draft.isSaving, let currentVersion else { return }
        guard let target = AppUpdateInstaller.installedApp else {
            failure = InstallerError.installLocation.localizedDescription
            return
        }
        isBusy = true
        installing = true
        failure = nil
        if rollback { rollbackError = nil }
        defer {
            isBusy = false
            installing = false
        }
        do {
            let installer = try await AppUpdateInstaller.prepare(release, replacing: target, version: currentVersion, rollback: rollback)
            do {
                guard !store.isBusy, !draft.isSaving else {
                    throw InstallerError.command("Wait for myPins to finish saving before installing the update.")
                }
                if rollback, store.hasSyncedCanvasGroups, release.version < AppUpdateRelease.minimumGroupedCanvasRollbackVersion {
                    throw InstallerError.command(AppLanguage.text("No compatible previous release available."))
                }
                exitLock = try installer.launchHelper()
            } catch {
                installer.discard()
                throw error
            }
            NSApp.terminate(nil)
        } catch {
            if rollback { rollbackError = error.localizedDescription }
            else { failure = "Could not install the update. \(error.localizedDescription)" }
        }
    }
}
