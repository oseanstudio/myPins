// SPDX-License-Identifier: AGPL-3.0-or-later

import Combine
import Foundation
import MyPinsCore
import UniformTypeIdentifiers

@MainActor
final class MobileLibrary: ObservableObject {
    struct Decision: Identifiable {
        let id: UUID
        let host: String
    }
    @Published var decision: Decision?
    private var choice: (UUID, CaptureMode)?
    struct RepeatPrompt: Identifiable {
        let id: UUID
        let title: String
        let multiple: Bool
    }
    @Published var repeatPrompt: RepeatPrompt?
    private var repeatChoice: (UUID, DuplicateSession.Response, Bool)?
    private var handled: Set<UUID> = []
    private var skipPending: Set<UUID> = []
    private var queuedGroup: Set<UUID> = []
    private weak var queueStore: ClipStore?

    func respond(_ response: DuplicateSession.Response, to prompt: RepeatPrompt, remember: Bool) {
        if response == .skipAll { skipPending = queuedGroup }
        repeatChoice = (prompt.id, response, remember)
        repeatPrompt = nil
    }

    func resumeAfterDecision() {
        guard repeatChoice != nil else { return }
        Task { await drainInbox() }
    }

    func choose(_ mode: CaptureMode, for id: UUID) {
        choice = (id, mode)
        decision = nil
        Task { await drainInbox() }
    }

    @Published var linkedID: UUID?
    @Published private(set) var store: ClipStore?
    @Published private(set) var pendingCount = 0
    @Published private(set) var error: String?
    @Published private(set) var isConnecting = false
    private var isDraining = false
    @Published private(set) var isLocal = false
    @Published private(set) var fingerprint: String?
    @Published private(set) var offlineStatus: String?
    @Published private(set) var cloudIdentifier: String?
    @Published private(set) var pairingStatus: String?
    private var cloudSession: DevicePairing?
    private var checkingCloud = false
    private var acceptingReply = false
    private var replyMonitor: Task<Void, Never>?
    private var pairing: DevicePairing?
    private var maintaining = false
    private var restoring = false
    private var localURL: URL {
        EncryptedVault.defaultVaultLocation().0
    }
    private var importing = false
    private let importedKey = "myPinsInitialDeviceImport"
    private let bookmarkKey = "myPinsVaultFolder"
    private let pendingFolderKey = "myPinsPendingFolder"

    func restore() async {
        guard store == nil, !restoring, !isConnecting else { return }
        restoring = true
        defer { restoring = false }
        do {
            guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else {
                try await openLocal()
                return
            }
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &stale)
            await connect(to: url, remember: stale)
            if store == nil, !UserDefaults.standard.bool(forKey: importedKey) {
                UserDefaults.standard.set(bookmark, forKey: pendingFolderKey)
                try await openLocal()
            }
        } catch {
            if store == nil, !UserDefaults.standard.bool(forKey: importedKey), let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) {
                UserDefaults.standard.set(bookmark, forKey: pendingFolderKey)
                try? await openLocal()
            }
            self.error = error.localizedDescription
        }
    }

    private func openLocal() async throws {
        let url = localURL
        let existing = FileManager.default.fileExists(atPath: url.appendingPathComponent("vault-meta.json").path)
        let newStore = try ClipStore(vaultURL: url, keyStore: MobileVaultKeyStore(vaultURL: url, local: true),
                                     openExistingVault: existing, keepIndexInMemory: true, searchResultLimit: .max)
        await endPairing()
        isLocal = true
        store = newStore
        error = nil
        await refresh()
    }

    func useLocal() async {
        guard !isConnecting, !isDraining, !importing else { return }
        do {
            UserDefaults.standard.removeObject(forKey: pendingFolderKey)
            try await openLocal()
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
        } catch { self.error = error.localizedDescription }
    }

    func connect(to url: URL, remember: Bool = true) async {
        guard !isConnecting, !isDraining, !importing else {
            error = "myPins is finishing a sync. Try opening the folder again in a moment."
            return
        }
        isConnecting = true
        defer { isConnecting = false }
        do {
            guard url.startAccessingSecurityScopedResource() else {
                error = "Files couldn’t grant access. " + VaultFolderChoice.instructions
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                error = "Select the myPins folder itself, not a file inside it. " + VaultFolderChoice.instructions
                return
            }
            let folder = try CloudLibraryFolder.resolve(in: url)
            guard CloudLibraryFolder.hasManifest(folder) else {
                let pending = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(pending, forKey: pendingFolderKey)
                error = "Waiting for the Mac library in myPins. Open myPins on your Mac. This device will retry automatically."
                return
            }
            let newStore = try ClipStore(
                vaultURL: folder, keyStore: MobileVaultKeyStore(vaultURL: folder),
                openExistingVault: true, useSecurityScopedVault: true, grantedFolder: url,
                keepIndexInMemory: true, searchResultLimit: .max
            )
            if remember {
                let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            }
            UserDefaults.standard.removeObject(forKey: pendingFolderKey)
            await endPairing()
            isLocal = false
            store = newStore
            error = nil
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func unlock(with code: String) async {
        guard let store else { return }
        if await store.unlockWithRecoveryKey(code) {
            error = nil
            await refresh()
        } else {
            error = store.lastError
        }
    }

    func unlock(withPassphrase passphrase: String) async {
        guard let store else { return }
        if await store.unlockWithSyncPassphrase(passphrase) {
            error = nil
            await refresh()
        } else {
            error = store.lastError
        }
    }

    func importFile(_ url: URL, folder: String?) async throws {
        try await Task.detached(priority: .userInitiated) {
            try IncomingPin.queue(file: url, folder: folder, in: IncomingPin.appInbox())
        }.value
        await drainInbox()
    }

    func paste(_ provider: NSItemProvider, folder: String?) async throws {
        try await PinProvider.save(provider, folder: folder, to: IncomingPin.appInbox())
        await drainInbox()
    }

    func save(text: String, folder: String? = nil) async -> Bool {
        do {
            try IncomingPin.queue(text: text, folder: folder, in: IncomingPin.appInbox())
            await drainInbox()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func receive(_ url: URL) async {
        if url.scheme == "mypins", url.host == "item" { linkedID = UUID(uuidString: url.lastPathComponent); return }
        do {
            if url.isFileURL {
                try IncomingPin.queue(file: url, in: IncomingPin.appInbox())
                await drainInbox()
            } else if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
                _ = await save(text: url.absoluteString)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func stage(_ name: String) {
        UserDefaults.standard.set(name, forKey: "myPinsSyncStage")
    }

    private func endPairing() async {
        replyMonitor?.cancel()
        replyMonitor = nil
        let session = cloudSession
        cloudSession = nil
        cloudIdentifier = nil
        pairingStatus = nil
        await session?.request.finish()
    }

    // File providers can stall a coordinated directory read. The paired
    // device channel should remain usable while that operation is pending.
    private func watchReply(_ session: DevicePairing, mirror: URL, current: ClipStore) {
        guard replyMonitor == nil else { return }
        replyMonitor = Task { [weak self, weak current] in
            while session.request.active && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, let current, self.store === current,
                      self.cloudSession?.request.id == session.request.id, !current.isUnlocked else { return }
                if let reply = try? await session.approvedKey(mirror: mirror, localOnly: true) {
                    await self.accept(reply, session: session, current: current)
                    if current.isUnlocked { await self.refresh() }
                    return
                }
            }
        }
    }

    private func accept(_ reply: String, session: DevicePairing, current: ClipStore) async {
        guard !acceptingReply, store === current, !current.isUnlocked,
              cloudSession?.request.id == session.request.id, session.request.active else { return }
        acceptingReply = true
        defer { acceptingReply = false }
        stage("checking-approval")
        pairingStatus = "Mac connected. Opening your pins…"
        let accepted = await current.unlockWithRecoveryKey(reply)
        guard store === current, cloudSession?.request.id == session.request.id else { return }
        await endPairing()
        if !accepted {
            stage("unlock-failed")
            pairingStatus = current.lastError ?? "Could not open the library. Retrying."
        } else {
            error = nil
            stage("unlocked")
        }
    }

    // Keep the private key alive even if SwiftUI recycles a Form section,
    // the user opens Settings, or the phone briefly goes to sleep.
    private func checkCloud(_ current: ClipStore) async {
        guard !checkingCloud, let root = current.vaultStatus?.vaultURL else { return }
        checkingCloud = true
        defer { checkingCloud = false }
        do {
            if cloudSession?.request.active != true {
                await endPairing()
                stage("requesting")
                let fresh = try await DevicePairing(in: root)
                guard store === current, !isLocal, !current.isUnlocked else {
                    await fresh.request.finish()
                    return
                }
                cloudSession = fresh
                cloudIdentifier = fresh.request.fingerprint
            }
            guard let session = cloudSession else { return }
            var mirror: URL?
            #if LIVECONTAINER
            let support = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let proof = support.appendingPathComponent("myPinsCloudPair", isDirectory: true)
            mirror = proof
            if !FileManager.default.fileExists(atPath: proof.appendingPathComponent(session.request.id + ".request").path) {
                do { try session.publishRequest(in: proof) }
                catch {
                    stage("device-proof-failed")
                    pairingStatus = "Automatic approval is unavailable. Use the matching device option below."
                }
            }
            watchReply(session, mirror: proof, current: current)
            #endif
            if pairingStatus == nil { stage("waiting-for-approval") }
            guard let reply = try await session.approvedKey(mirror: mirror), store === current,
                  cloudSession?.request.id == session.request.id else { return }
            await accept(reply, session: session, current: current)
        } catch {
            stage("pairing-error")
            pairingStatus = error.localizedDescription
        }
    }

    private var activity: VaultActivity?
    private weak var observedStore: ClipStore?

    func poll() async {
        guard !importing, !isConnecting else { return }
        guard let store, store === observedStore, store.isUnlocked,
              !store.isBusy, store.lastError == nil, activity?.needsRefresh() == false,
              UserDefaults.standard.data(forKey: pendingFolderKey) == nil else {
            await refresh()
            return
        }
        // Pasted and shared items live outside the vault. Always drain those.
        await drainInbox()
        #if LIVECONTAINER
        if isLocal, !maintaining {
            maintaining = true
            defer { maintaining = false }
            do { try await receiveFromMac(store) }
            catch { offlineStatus = error.localizedDescription }
        }
        #endif
    }

    func refresh() async {
        guard !importing else { return }
        if store == nil {
            await restore()
            return
        }
        if !isConnecting, let pending = UserDefaults.standard.data(forKey: pendingFolderKey) {
            do {
                var stale = false
                let folder = try URL(resolvingBookmarkData: pending, options: [.withoutUI], bookmarkDataIsStale: &stale)
                await connect(to: folder)
                if UserDefaults.standard.data(forKey: pendingFolderKey) == nil { return }
            } catch {
                self.error = error.localizedDescription
            }
        }
        if !isLocal, let store, !store.isUnlocked, cloudSession != nil {
            await checkCloud(store)
            guard self.store === store, store.isUnlocked else { return }
        } else {
            if let current = store, current.isUnlocked, !current.isBusy, let root = current.vaultStatus?.vaultURL {
                // Subscribe before the read. A write during the scan must cause another pass.
                let next = await Task.detached(priority: .utility) { VaultActivity(root: root) }.value
                guard current === store else { return }
                activity = next
                observedStore = current
            } else { activity = nil }
            await store?.refreshStateFromVault()
        }
        if !isLocal, let store, !store.isUnlocked {
            await checkCloud(store)
            guard self.store === store, store.isUnlocked else { return }
        }
        if !isLocal, let store, store.isUnlocked,
           !UserDefaults.standard.bool(forKey: importedKey),
           FileManager.default.fileExists(atPath: localURL.appendingPathComponent("vault-meta.json").path) {
            importing = true
            defer { importing = false }
            do {
                let source = try EncryptedVault(vaultURL: localURL,
                    keyStore: MobileVaultKeyStore(vaultURL: localURL, local: true), openExisting: true)
                guard let destination = try await store.basicClipsArchive()?.vault else { return }
                try await destination.importDeviceLibrary(from: source)
                UserDefaults.standard.set(true, forKey: importedKey)
                await store.refreshStateFromVault()
                error = nil
            } catch {
                stage("import-pending")
                self.error = "Device pins are waiting to sync. " + error.localizedDescription
            }
        }
        await drainInbox()
        guard !maintaining, let store, store.isUnlocked else { return }
        maintaining = true
        defer { maintaining = false }
        do {
            if !isLocal {
                pairing = nil
                fingerprint = nil
                stage("connected")
                store.cacheOfflineFiles()
                offlineStatus = "iCloud sync is on. Media downloads as you browse."
            } else {
                #if LIVECONTAINER
                try await receiveFromMac(store)
                #endif
            }
        } catch { offlineStatus = error.localizedDescription }
    }

    private func receiveFromMac(_ store: ClipStore) async throws {
        let root = URL.documentsDirectory.appendingPathComponent("myPinsPair", isDirectory: true)
        let fm = FileManager.default
        if pairing?.request.active != true {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                let name = file.deletingPathExtension().lastPathComponent
                guard name.count == 64, name.allSatisfy({ $0.isHexDigit }),
                      ["request", "approval", "snapshot"].contains(file.pathExtension) else { continue }
                try fm.removeItem(at: file)
            }
            pairing = try await DevicePairing(in: root)
            fingerprint = pairing?.request.fingerprint
        }
        guard let pairing, fm.fileExists(atPath: root.appendingPathComponent(pairing.request.id + ".approval").path),
              let archive = try await store.basicClipsArchive(), self.store === store else { return }
        importing = true
        defer { importing = false }
        offlineStatus = "Saving your Mac pins…"
        if try await archive.vault.receivePhoneSnapshot(pairing, in: root) {
            await pairing.request.finish()
            let copy = root.appendingPathComponent(pairing.request.id + ".snapshot")
            try? fm.removeItem(at: copy)
            self.pairing = nil
            fingerprint = nil
            await store.refreshStateFromVault()
            offlineStatus = "Mac pins saved on this device"
        }
    }

    private func inboxes() throws -> [URL] {
        var directories = [try IncomingPin.appInbox()]
        if let shared = IncomingPin.sharedInbox { directories.append(shared) }
        return directories
    }

    private func updatePendingCount() throws {
        let count = try inboxes().reduce(0) { try $0 + IncomingPin.pending(in: $1).count }
        if count != pendingCount { pendingCount = count }
    }

    private func drainInbox() async {
        guard !isDraining else { return }
        isDraining = true
        defer { isDraining = false }
        do {
            try updatePendingCount()
            guard let store, store.isUnlocked, !store.isBusy, pendingCount > 0 else { return }
            if queueStore !== store {
                queueStore = store
                skipPending.removeAll()
                handled.removeAll()
                repeatPrompt = nil
                choice = nil
                repeatChoice = nil
            }
            guard repeatPrompt == nil, decision == nil else { return }
            let directories = try inboxes().flatMap { try IncomingPin.pending(in: $0) }
            queuedGroup = Set(directories.compactMap { UUID(uuidString: $0.lastPathComponent) })
            skipPending.formIntersection(queuedGroup)
            for directory in directories {
                let pin = try IncomingPin.read(from: directory)
                let batch = pin.filename == nil ? pin.text.flatMap(ImportArguments.linkList) : nil
                let values = batch ?? [pin.text ?? Clip.clipboardFileURL]
                for (offset, input) in values.enumerated() {
                    guard self.store === store, store.isUnlocked, !Task.isCancelled else { return }
                    let id = ImportArguments.queuedID(pin.id, offset: offset)
                    if handled.contains(id) { continue }
                    if await store.containsPin(withID: id) { continue }
                    let attachment = try attachment(for: pin, in: directory)
                    let selected = choice?.0 == id ? choice?.1 : nil
                    if selected == nil, attachment == nil, store.captureMode(for: input) == .ask {
                        if decision == nil {
                            decision = Decision(id: id, host: PostExtractor.normalizeInputURL(input)?.host ?? "")
                        }
                        return
                    }
                    let duplicates = DuplicateSession(multiple: pendingCount > 1 || values.count > 1) { [weak self] title, multiple in
                        guard let self, self.store === store else { return (.later, false) }
                        if let answer = self.repeatChoice, answer.0 == id { return (answer.1, answer.2) }
                        if self.skipPending.contains(pin.id) { return (.skip, false) }
                        self.repeatPrompt = RepeatPrompt(id: id, title: title, multiple: multiple)
                        return (.later, false)
                    }
                    guard await store.savePost(
                        rawURL: input, folder: pin.folder, attachedFile: attachment,
                        archiveInBackground: batch == nil, pinID: id, captureChoice: selected,
                        keepLinkOnFailure: batch != nil, duplicates: duplicates
                    ) != nil else {
                        if repeatPrompt != nil { return }
                        error = store.lastError ?? "The pin is queued and will retry when iCloud Drive is available."
                        return
                    }
                    handled.insert(id)
                    if repeatChoice?.0 == id { repeatChoice = nil }
                    if choice?.0 == id { choice = nil }
                }
                try FileManager.default.removeItem(at: directory)
                pendingCount = max(0, pendingCount - 1)
                for offset in values.indices { handled.remove(ImportArguments.queuedID(pin.id, offset: offset)) }
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func attachment(for pin: IncomingPin, in directory: URL) throws -> PinAttachment? {
        guard let filename = pin.filename, let identifier = pin.typeIdentifier else { return nil }
        let data = try Data(contentsOf: directory.appendingPathComponent("attachment"), options: .mappedIfSafe)
        let declared = UTType(identifier) ?? .data
        let type = declared == .data || declared == .item || declared.isDynamic
            ? PreviewContent.type(data) ?? UTType(filenameExtension: (filename as NSString).pathExtension) ?? declared : declared
        let ext = type.preferredFilenameExtension
        let name = (filename as NSString).pathExtension.isEmpty && ext != nil ? filename + "." + (ext ?? "") : filename
        let kind: MediaKind = if type.conforms(to: .image) {
            .image
        } else if type.conforms(to: .movie) {
            .video
        } else if type.conforms(to: .audio) {
            .audio
        } else {
            .document
        }
        return PinAttachment(
            data: data, mimeType: type.preferredMIMEType ?? "application/octet-stream", kind: kind, filename: name
        )
    }
}
