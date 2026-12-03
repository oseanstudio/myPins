// SPDX-License-Identifier: AGPL-3.0-or-later

import ServiceManagement
import SwiftUI

@MainActor
final class LoginItem: ObservableObject {
    private static let configuredKey = "DidSetUpLoginItem"

    @Published private(set) var status: SMAppService.Status = .notFound
    @Published private(set) var message: String?

    var canRegister: Bool { AppUpdateInstaller.installedApp != nil }

    func registerByDefault() {
        refresh()
        guard canRegister, !UserDefaults.standard.bool(forKey: Self.configuredKey) else { return }
        if status == .notRegistered { changeRegistration(enabled: true) }
        if status == .enabled || status == .requiresApproval {
            UserDefaults.standard.set(true, forKey: Self.configuredKey)
        }
    }

    func refresh() {
        status = canRegister ? SMAppService.mainApp.status : .notFound
    }

    func setEnabled(_ enabled: Bool) {
        changeRegistration(enabled: enabled)
        if message == nil || status == .requiresApproval {
            UserDefaults.standard.set(true, forKey: Self.configuredKey)
        }
    }

    func approve() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func changeRegistration(enabled: Bool) {
        guard canRegister else { return }
        message = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = error.localizedDescription
        }
        refresh()
        if status == .requiresApproval { message = nil }
    }
}
