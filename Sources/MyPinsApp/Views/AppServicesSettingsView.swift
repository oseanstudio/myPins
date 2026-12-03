// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import ServiceManagement
import SwiftUI

struct AppServicesSettingsView: View {
    @ObservedObject var store: ClipStore
    @EnvironmentObject private var updater: AppUpdater
    @EnvironmentObject private var loginItem: LoginItem

    var body: some View {
        GroupBox("App") {
            VStack(alignment: .leading, spacing: 8) {
                loginControls
                Divider()
                updateControls
            }
            .padding(4)
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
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

    @ViewBuilder private var updateControls: some View {
        Text(updater.currentVersion.map { "myPins \($0)" } ?? "myPins development build")
            .font(.caption)
            .foregroundStyle(.secondary)
        Toggle("Automatically check for updates", isOn: $updater.automaticallyChecks)

        HStack {
            if let update = updater.available {
                Button("Update to \(update.version) & Relaunch") {
                    Task { await updater.install(whileIdle: store) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(updater.isBusy || store.isBusy)
            } else {
                Button("Check for Updates…") {
                    Task { await updater.check() }
                }
                .disabled(updater.isBusy || updater.currentVersion == nil)
            }
            Link("GitHub Releases", destination: AppUpdateRelease.releasesPage)
        }
        .controlSize(.small)

        if let message = updater.message {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
