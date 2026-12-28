// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import ServiceManagement
import SwiftUI

struct AppServicesSettingsView: View {
    @ObservedObject var store: ClipStore
    @ObservedObject var draft: PinCaptureDraft
    @State private var previous: AppUpdateRelease?
    @State private var confirmRollback = false
    @EnvironmentObject private var updater: AppUpdater
    @EnvironmentObject private var loginItem: LoginItem

    private var rollbackMinimum: AppVersion? {
        guard updater.supportsRollback, !updater.isBusy, !store.isBusy, !draft.isSaving else { return nil }
        return store.hasSyncedCanvasGroups ? AppUpdateRelease.minimumGroupedCanvasRollbackVersion
            : AppUpdateRelease.minimumRollbackVersion
    }

    var body: some View {
        Section("General") {
            loginControls
            LabeledContent("Version") {
                HStack(spacing: 10) {
                    Text(updater.currentVersion?.description ?? "Development build")
                        .foregroundStyle(.secondary)
                    Link("GitHub Releases", destination: AppUpdateRelease.releasesPage)
                }
            }
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
        Section("Updates") {
            Toggle("Include Beta Updates", isOn: Binding(
                get: { updater.includesBeta },
                set: { value in Task { await updater.setIncludesBeta(value) } }
            ))
            .disabled(updater.isBusy || updater.currentVersion == nil)
            ReleaseHistoryButton(includeBeta: updater.includesBeta, rollbackMinimum: rollbackMinimum) { release in
                Task { await updater.rollBack(to: release, whileIdle: store, draft: draft) }
            }
            if updater.supportsRollback {
                Button("Roll Back", systemImage: "arrow.uturn.backward") {
                    Task {
                        previous = await updater.checkPreviousRelease(requiresCanvasGroups: store.hasSyncedCanvasGroups)
                        confirmRollback = previous != nil
                    }
                }
                .disabled(updater.isBusy || store.isBusy || draft.isSaving)
                if let message = updater.rollbackError {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .alert("Install Previous Version?", isPresented: $confirmRollback, presenting: previous) { release in
            Button("Roll Back") { Task { await updater.rollBack(to: release, whileIdle: store, draft: draft) } }
            Button("Cancel", role: .cancel) {}
        } message: { release in
            Text("myPins will restart with version \(release.version.description). Your library stays in place.")
        }
    }

    @ViewBuilder private var loginControls: some View {
        if loginItem.status == .requiresApproval {
            Button("Approve Launch at Login…") { loginItem.approve() }
                .controlSize(.small)
        } else {
            Toggle("Launch at Login", isOn: Binding(
                get: { loginItem.status == .enabled },
                set: { loginItem.setEnabled($0) }
            ))
            .disabled(!loginItem.canRegister)
        }
        if let message = loginItem.message {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
