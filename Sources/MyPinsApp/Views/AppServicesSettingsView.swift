// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import ServiceManagement
import SwiftUI

struct AppServicesSettingsView: View {
    @EnvironmentObject private var updater: AppUpdater
    @EnvironmentObject private var loginItem: LoginItem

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
