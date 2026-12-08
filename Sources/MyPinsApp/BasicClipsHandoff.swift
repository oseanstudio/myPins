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
        let acceptsWebLocations: Bool

        @MainActor
        func acceptsLink(_ url: URL) -> Bool {
            acceptsWebLocations || BasicClipsDrop.canOpen(url, with: app)
        }
    }

    private enum Item {
        case link(URL)
        case attachment(ArchivedMedia)

        var id: BasicClipsDeliveryID {
            switch self {
            case .link(let url): .link(url)
            case .attachment(let media): media.kind == .image ? .image(media.sha256) : .file(media.sha256)
            }
        }

        static func items(in pin: Clip) -> [Self] {
            let link: [Self] = BasicClipsShortcut.webURL(for: pin).map { [.link($0)] } ?? []
            let files = pin.media.filter { $0.originalURL == Clip.attachmentFileSource }
            return link + (BasicClipsShortcut.imagesToSend(for: pin) + files).map { .attachment($0) }
        }
    }

    private enum HandoffError: LocalizedError {
        case unsupportedFile
        case filePreparationFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedFile: "Some files are waiting for a compatible BasicClips importer."
            case .filePreparationFailed: "myPins couldn’t prepare a file for BasicClips."
            }
        }
    }

    @Published private(set) var status: String?

    var installedAppURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID)
    }

    var directWebLinkStatus: String {
        guard let routes = currentRoutes() else { return "BasicClips required" }
        if routes.acceptsLink(URL(string: "https://example.com/")!) { return "Available" }
        if routes.acceptsLink(URL(string: "http://example.com/")!) { return "HTTP only" }
        return "Unavailable for this version"
    }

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
    private var shortcuts: Set<String> = []
    private var checkedShortcutsAt = Date.distantPast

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

    /// Native drops are sent from the vault so a copy survives an unconfirmed save.
    /// Existing shortcuts can still save directly when native import is unavailable.
    func saveCapture(link: URL?, attachment: PinAttachment?) async throws -> Bool {
        guard link != nil || attachment != nil, let routes = currentRoutes() else { return false }
        if let link, routes.acceptsLink(link) { return false }
        if let attachment, attachment.kind != .image { return false }
        let imageType = attachment.flatMap { UTType(mimeType: $0.mimeType) }
        if let imageType, BasicClipsDrop.canOpen(imageType, with: routes.app) { return false }
        let filenameExtension = imageType?.preferredFilenameExtension
        let shortcuts = await currentShortcuts()
        guard link == nil || shortcuts.contains(BasicClipsShortcut.name),
              attachment == nil || (filenameExtension != nil && shortcuts.contains(BasicClipsShortcut.imageName))
        else { return false }

        if let link {
            let receipt = try await transfer(.link(link)) {
                try await BasicClipsShortcut.send(link)
                return .saved
            }
            guard receipt == .saved else { return false }
        }
        if let image = attachment, let filenameExtension {
            let id = BasicClipsDeliveryID.image(VaultCrypto.sha256Hex(image.data))
            let receipt = try await transfer(id) {
                try await BasicClipsShortcut.sendImage(image.data, filenameExtension: filenameExtension)
                return .saved
            }
            guard receipt == .saved else { return false }
        }
        return true
    }

    private func currentRoutes() -> Routes? {
        guard let app = installedAppURL else { return nil }
        return Routes(app: app, acceptsWebLocations: BasicClipsDrop.acceptsWebLocationFiles(app))
    }

    private func currentShortcuts() async -> Set<String> {
        if Date().timeIntervalSince(checkedShortcutsAt) >= 15 {
            shortcuts = (try? await BasicClipsShortcut.installedShortcuts()) ?? []
            checkedShortcutsAt = Date()
        }
        return shortcuts
    }

    private func syncArchive(using store: ClipStore) async {
        shouldRetry = true
        guard let routes = currentRoutes() else {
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
                            Self.note(state, in: &messages)
                            continue
                        }
                        if let date = retryAfter[item.id], date > Date() {
                            Self.note("Some transfers are waiting for a retry.", in: &messages)
                            shouldRetry = true
                            continue
                        }
                        retryAfter.removeValue(forKey: item.id)
                        switch item {
                        case .link(let url):
                            if routes.acceptsLink(url) {
                                status = "Sending saved pins to BasicClips…"
                                let receipt = try await transfer(item.id) {
                                    try await Self.dropLink(url, routes: routes, store: store)
                                }
                                Self.note(receipt, in: &messages)
                            } else if !linkFailed {
                                if await currentShortcuts().contains(BasicClipsShortcut.name) {
                                    status = "Sending saved pins to BasicClips…"
                                    _ = try await transfer(item.id) {
                                        try await BasicClipsShortcut.send(url)
                                        return .saved
                                    }
                                } else {
                                    Self.note("This version of BasicClips has no direct link importer. Those links are saved in myPins.", in: &messages)
                                    shouldRetry = true
                                }
                            }
                        case .attachment(let media):
                            let type = media.filename.flatMap { UTType(filenameExtension: ($0 as NSString).pathExtension) }
                                ?? UTType(mimeType: media.mimeType)
                            if let type, BasicClipsDrop.canOpen(type, with: routes.app) {
                                status = "Sending archived files to BasicClips…"
                                let receipt = try await transfer(item.id) {
                                    let bytes = try await archive.vault.loadMediaData(for: media)
                                    guard let file = store.tempMediaURL(
                                        for: bytes, mimeType: media.mimeType, cacheKey: media.sha256, filename: media.filename
                                    ) else { throw HandoffError.filePreparationFailed }
                                    return try await BasicClipsDrop.send(file, to: routes.app)
                                }
                                Self.note(receipt, in: &messages)
                            } else if media.kind == .image, !imageShortcutFailed,
                                      let filenameExtension = type?.preferredFilenameExtension,
                                      await currentShortcuts().contains(BasicClipsShortcut.imageName) {
                                status = "Sending archived images to BasicClips…"
                                _ = try await transfer(item.id) {
                                    let bytes = try await archive.vault.loadMediaData(for: media)
                                    try await BasicClipsShortcut.sendImage(bytes, filenameExtension: filenameExtension)
                                    return .saved
                                }
                            } else {
                                Self.note(HandoffError.unsupportedFile.localizedDescription, in: &messages)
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
                            case .attachment: imageShortcutFailed = true
                            }
                        }
                    }
                }
            }
            if archive.downloadsPending {
                Self.note("Waiting for some pins to download from iCloud Drive.", in: &messages)
            }
            status = messages.isEmpty
                ? "No pins are waiting to be sent."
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

    private static func dropLink(_ url: URL, routes: Routes, store: ClipStore) async throws -> Receipt {
        if BasicClipsDrop.canOpen(url, with: routes.app) {
            return try await BasicClipsDrop.send(url, to: routes.app)
        }
        let digest = VaultCrypto.sha256Hex(Data(url.absoluteString.utf8))
        let data = try BasicClipsDrop.webLocationData(for: url)
        guard routes.acceptsWebLocations, let file = store.tempMediaURL(
            for: data, mimeType: "application/x-webloc", cacheKey: "link-\(digest)"
        ) else { throw HandoffError.filePreparationFailed }
        return try await BasicClipsDrop.send(file, to: routes.app)
    }

    private static func note(_ message: String, in messages: inout [String]) {
        if !messages.contains(message) { messages.append(message) }
    }

    private static func note(_ receipt: Receipt, in messages: inout [String]) {
        switch receipt {
        case .handedOff:
            note("macOS accepted the handoff to BasicClips. Check the BasicClips library to confirm the save and iPhone sync.", in: &messages)
        case .inFlight:
            note("Some earlier transfers need confirmation in BasicClips.", in: &messages)
        case .saved:
            break
        }
    }
}
