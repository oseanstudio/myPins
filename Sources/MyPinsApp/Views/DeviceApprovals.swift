// SPDX-License-Identifier: AGPL-3.0-or-later
import LocalAuthentication
import MyPinsCore
import SwiftUI

struct DeviceApprovals: View {
    @ObservedObject var store: ClipStore
    @State private var requests: [DeviceRequest] = []
    @State private var isAuthenticating = false
    @State private var iPhoneFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(requests) { request in
                Button(AppLanguage.text("Approve Device ") + request.fingerprint, systemImage: "checkmark.icloud") {
                    approve(request)
                }
                .disabled(!store.isUnlocked || isAuthenticating)
            }
            if !requests.isEmpty {
                Text("Approve only if the identifier matches your iPhone or iPad. This grants access to all pins.")
            }
            if let iPhoneFeedback { Text(iPhoneFeedback).font(.caption) }
        }
        .padding(requests.isEmpty && iPhoneFeedback == nil ? 0 : 10)
        .task(id: store.vaultStatus?.vaultURL) {
            requests = []
            iPhoneFeedback = nil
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
                iPhoneFeedback = "Approved. Your device will connect automatically."
            } catch { iPhoneFeedback = error.localizedDescription }
        }
    }

}
