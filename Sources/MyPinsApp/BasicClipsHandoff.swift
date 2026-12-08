// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI

@MainActor
final class BasicClipsHandoff: ObservableObject {
    enum Status {
        case sending
        case completed
        case failed(String)

        var message: String {
            switch self {
            case .sending: "Running the BasicClips shortcut…"
            case .completed: "BasicClips shortcut completed."
            case .failed(let message): message
            }
        }
    }

    private static let autoSendKey = "AutomaticallySendLinksToBasicClips"

    @Published var automaticallySends = UserDefaults.standard.bool(forKey: BasicClipsHandoff.autoSendKey) {
        didSet {
            UserDefaults.standard.set(automaticallySends, forKey: Self.autoSendKey)
            if !automaticallySends {
                pending.removeAll()
                if case .sending? = status { return }
                status = nil
            }
        }
    }
    @Published private(set) var status: Status?
    private var pending: [URL] = []

    func sendNewPin(_ pin: Clip) {
        guard automaticallySends, let url = BasicClipsShortcut.webURL(for: pin) else { return }
        pending.append(url)
        if case .sending? = status { return }
        status = .sending
        Task { await sendPendingLinks() }
    }

    private func sendPendingLinks() async {
        var lastFailure: String?
        while !pending.isEmpty {
            let url = pending.removeFirst()
            do {
                try await BasicClipsShortcut.send(url)
            } catch {
                lastFailure = error.localizedDescription
            }
        }
        status = automaticallySends ? (lastFailure.map { .failed($0) } ?? .completed) : nil
    }
}
