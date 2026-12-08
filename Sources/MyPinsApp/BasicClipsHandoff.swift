// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Combine
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BasicClipsHandoff: ObservableObject {
    private static let bundleID = "BasicAppleGuy.BasicClips"

    private typealias Receipt = BasicClipsReceipts.State

    private struct Routes {
        let app: URL
        let shortcuts: Set<String>

        var canSaveLinks: Bool { shortcuts.contains(BasicClipsShortcut.name) }
        var canSaveImageWithConfirmation: Bool { shortcuts.contains(BasicClipsShortcut.imageName) }
    }

    private enum Item {
        case link(URL)
        case image(ArchivedMedia)

        var id: BasicClipsDeliveryID {
            switch self {
            case .link(let url): .link(url)
            case .image(let media): .image(media.sha256)
            }
        }

        static func items(in pin: Clip) -> [Self] {
            let link: [Self] = BasicClipsShortcut.webURL(for: pin).map { [.link($0)] } ?? []
            return link + BasicClipsShortcut.imagesToSend(for: pin).map { .image($0) }
        }
    }

    private enum HandoffError: LocalizedError {
        case unsupportedImage
        case fileOpenFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedImage: "Some images are waiting for a compatible BasicClips file importer."
            case .fileOpenFailed: "BasicClips could not open the archived image."
            }
        }
    }

    @Published private(set) var status: String?

    private let receipts = BasicClipsReceipts(
        directory: EncryptedVault.defaultVaultLocation().0.deletingLastPathComponent()
            .appendingPathComponent("BasicClips Receipts", isDirectory: true)
    )
    private var vaultObserver: AnyCancellable?
    private var transferTask: Task<Receipt, Error>?
    private var scanTask: Task<Void, Never>?
    private var rescanRequested = false
    private var shouldRetry = true
    private var retryAfter: [BasicClipsDeliveryID: Date] = [:]
    private var lastRoutes: Routes?
    private var checkedRoutesAt = Date.distantPast

    func start(using store: ClipStore) {
        vaultObserver = store.$vaultStatus.sink { [weak self, weak store] status in
            guard status != nil, let store else { return }
            Task { @MainActor in self?.requestSync(using: store) }
        }

        Task { [weak self, weak store] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, let store else { return }
                if self.shouldRetry { self.requestSync(using: store) }
            }
        }
    }

    func requestSync(using store: ClipStore) {
        rescanRequested = true
        guard scanTask == nil else { return }
        scanTask = Task { [weak self, weak store] in
            guard let self else { return }
            defer { self.scanTask = nil }
            guard let store else { return }
            repeat {
                self.rescanRequested = false
                await self.syncArchive(using: store)
            } while self.rescanRequested
        }
    }

    /// An ordinary capture only goes to the myPins vault if BasicClips can't confirm every part.
    func saveCapture(link: URL?, image: Data?) async throws -> Bool {
        guard link != nil || image != nil, let routes = await currentRoutes(),
              link == nil || routes.canSaveLinks,
              image == nil || routes.canSaveImageWithConfirmation else { return false }

        if let link {
            let receipt = try await transfer(.link(link)) {
                try await BasicClipsShortcut.send(link)
                return .saved
            }
            guard receipt == .saved else { return false }
        }
        if let image {
            let id = BasicClipsDeliveryID.image(VaultCrypto.sha256Hex(image))
            let receipt = try await transfer(id) {
                try await BasicClipsShortcut.sendImage(image, filenameExtension: "png")
                return .saved
            }
            guard receipt == .saved else { return false }
        }
        return true
    }

    private func currentRoutes() async -> Routes? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else {
            lastRoutes = nil
            return nil
        }
        if let lastRoutes, lastRoutes.app == app, Date().timeIntervalSince(checkedRoutesAt) < 15 {
            return lastRoutes
        }
        let names = (try? await BasicClipsShortcut.installedShortcuts()) ?? []
        let routes = Routes(app: app, shortcuts: names)
        lastRoutes = routes
        checkedRoutesAt = Date()
        return routes
    }

    private func syncArchive(using store: ClipStore) async {
        shouldRetry = true
        guard let routes = await currentRoutes() else {
            status = "Install BasicClips on this Mac to start automatic delivery."
            return
        }

        do {
            guard let archive = try await store.basicClipsArchive() else {
                status = "Open and unlock the myPins vault to send earlier pins."
                return
            }
            let vaultURL = store.vaultStatus?.vaultURL
            var seen = Set<BasicClipsDeliveryID>()
            var messages: [String] = []
            var linkFailed = false
            var imageShortcutFailed = false
            shouldRetry = archive.downloadsPending

            for pin in archive.clips.reversed() {
                for item in Item.items(in: pin) where seen.insert(item.id).inserted {
                    guard store.vaultStatus?.vaultURL == vaultURL else { return }
                    do {
                        if let state = try await receipts.state(for: item.id) {
                            if state == .inFlight {
                                Self.note("Some earlier transfers need confirmation in BasicClips.", in: &messages)
                            }
                            continue
                        }
                        if let date = retryAfter[item.id], date > Date() {
                            Self.note("Some transfers are waiting for a retry.", in: &messages)
                            shouldRetry = true
                            continue
                        }
                        retryAfter.removeValue(forKey: item.id)
                        switch item {
                        case .link(let url) where routes.canSaveLinks && !linkFailed:
                            status = "Sending saved pins to BasicClips…"
                            _ = try await transfer(item.id) {
                                try await BasicClipsShortcut.send(url)
                                return .saved
                            }
                        case .link where !routes.canSaveLinks:
                            Self.note("Add the BasicClips link shortcut to send saved links.", in: &messages)
                            shouldRetry = true
                        case .link:
                            break
                        case .image(let media):
                            let type = UTType(mimeType: media.mimeType)
                            if routes.canSaveImageWithConfirmation, !imageShortcutFailed,
                               let filenameExtension = type?.preferredFilenameExtension {
                                status = "Sending archived images to BasicClips…"
                                _ = try await transfer(item.id) {
                                    let bytes = try await archive.vault.loadMediaData(for: media)
                                    try await BasicClipsShortcut.sendImage(bytes, filenameExtension: filenameExtension)
                                    return .saved
                                }
                            } else if let type, Self.includes(routes.app, in: NSWorkspace.shared.urlsForApplications(toOpen: type)) {
                                status = "Sending archived images to BasicClips…"
                                _ = try await transfer(item.id) {
                                    let bytes = try await archive.vault.loadMediaData(for: media)
                                    guard let file = store.tempMediaURL(
                                        for: bytes, mimeType: media.mimeType, cacheKey: media.sha256
                                    ) else { throw HandoffError.fileOpenFailed }
                                    try await Self.openImage(file, with: routes.app)
                                    return .handedOff
                                }
                            } else {
                                Self.note(HandoffError.unsupportedImage.localizedDescription, in: &messages)
                                shouldRetry = true
                            }
                        }
                    } catch {
                        retryAfter[item.id] = Date().addingTimeInterval(300)
                        Self.note(error.localizedDescription, in: &messages)
                        shouldRetry = true
                        if error is BasicClipsShortcut.ShortcutError {
                            switch item {
                            case .link: linkFailed = true
                            case .image: imageShortcutFailed = true
                            }
                        }
                    }
                }
            }
            if archive.downloadsPending {
                Self.note("Waiting for some pins to download from iCloud Drive.", in: &messages)
            }
            status = messages.isEmpty
                ? "All available saved links and images have been handed to BasicClips."
                : messages.joined(separator: " ")
        } catch {
            status = error.localizedDescription
            shouldRetry = true
        }
    }

    private func transfer(
        _ id: BasicClipsDeliveryID, operation: @escaping @MainActor () async throws -> Receipt
    ) async throws -> Receipt {
        while let transferTask { _ = await transferTask.result }
        let task = Task {
            defer { self.transferTask = nil }
            if let state = try await self.receipts.state(for: id) { return state }
            guard try await self.receipts.begin(id) else {
                return try await self.receipts.state(for: id) ?? .inFlight
            }
            let state: Receipt
            do {
                state = try await operation()
            } catch BasicClipsShortcut.ShortcutError.interrupted {
                throw BasicClipsShortcut.ShortcutError.interrupted
            } catch BasicClipsShortcut.ShortcutError.unconfirmedImage {
                throw BasicClipsShortcut.ShortcutError.unconfirmedImage
            } catch {
                try await self.receipts.releaseAfterFailure(id)
                throw error
            }
            try await self.receipts.finish(id, as: state)
            return state
        }
        transferTask = task
        return try await task.value
    }

    // The same file-opening route macOS uses for a drop onto an application's Dock icon.
    private static func openImage(_ file: URL, with app: URL) async throws {
        guard includes(app, in: NSWorkspace.shared.urlsForApplications(toOpen: file)) else {
            throw HandoffError.unsupportedImage
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration) { running, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if running == nil {
                    continuation.resume(throwing: HandoffError.fileOpenFailed)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private static func note(_ message: String, in messages: inout [String]) {
        if !messages.contains(message) { messages.append(message) }
    }

    private static func includes(_ app: URL, in candidates: [URL]) -> Bool {
        candidates.contains { $0.standardizedFileURL.path == app.standardizedFileURL.path }
    }
}
