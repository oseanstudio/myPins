// SPDX-License-Identifier: AGPL-3.0-or-later

import CryptoKit
import CoreImage
import WebKit
import Foundation
import ImageIO
import SQLite3
import XCTest
@testable import MyPinsCore

final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    var responses: [String: HTTPResponseData] = [:]

    func get(_ url: URL, headers: [String: String]) async throws -> HTTPResponseData {
        if let hit = responses[url.absoluteString] {
            return hit
        }
        return HTTPResponseData(data: Data(), statusCode: 404, mimeType: nil, finalURL: url)
    }
}

final class MyPinsCoreTests: XCTestCase {
    func testQuickTagsUseLibraryCountsAndRetainAppliedNames() {
        let active = Clip(url: "https://example.test", title: "Fixture", tags: [
            "First", "first", "B", "C", "D", "E", "F", "G"
        ])
        let second = Clip(url: "https://example.test/2", title: "Other Folder", tags: ["G"], folder: "Other")
        var trashed = Clip(url: "https://example.test/3", title: "Trash", tags: ["A"])
        trashed.trashedAt = .now
        let counts = SidebarCounts([active, second, trashed])
        XCTAssertEqual(counts.quickTags, ["G", "B", "C", "D", "E", "F"])
        XCTAssertEqual(QuickTagActions.choices(applied: ["g", "personal", "PERSONAL"],
                                              frequent: counts.quickTags),
                       ["g", "personal", "B", "C", "D", "E", "F"])
    }

    func testYouTubeDirectQualityAndRestrictions() throws {
        let input = try XCTUnwrap(URL(string: "https://youtu.be/testvideo01?tracking=test"))
        let watch = try XCTUnwrap(YouTubeMovie.watchURL(input))
        XCTAssertEqual(watch.absoluteString, "https://www.youtube.com/watch?v=testvideo01")
        XCTAssertNil(YouTubeMovie.watchURL(URL(string: "https://youtube.com.example.org/watch?v=testvideo01")!))
        XCTAssertNil(YouTubeMovie.watchURL(URL(string: "https://youtube.com/watch?v=short")!))
        func movie(_ height: Int, host: String = "cache.googlevideo.com", length: Int = 100) -> [String:Any] {
            ["url":"https://"+host+"/videoplayback?size="+String(height),
             "mimeType":"video/mp4; codecs=avc1, mp4a", "height":height, "contentLength":String(length)]
        }
        var locked = movie(480)
        locked["signatureCipher"] = "unavailable"
        func page(_ status: String) throws -> Data {
            let data = try JSONSerialization.data(withJSONObject: [
                "videoDetails": ["videoId":"testvideo01","title":"a } in a title"],
                "playabilityStatus": ["status":status],
                "streamingData": ["formats":[movie(1080), movie(720), movie(360), locked,
                    movie(480, host:"cache.googlevideo.com.example.org"), movie(480, length:1000)]]
            ])
            return Data("<script>var ytInitialPlayerResponse = ".utf8) + data + Data(";</script>".utf8)
        }
        let data = try page("OK")
        XCTAssertEqual(YouTubeMovie.choices(data, watch: watch, height: 720, limit: 200).map { $0.query }, ["size=720", "size=360"])
        XCTAssertTrue(YouTubeMovie.choices(data, watch: watch, height: 0, limit: 200).isEmpty)
        XCTAssertTrue(YouTubeMovie.choices(try page("LOGIN_REQUIRED"), watch: watch, height: 1080, limit: 200).isEmpty)
        XCTAssertTrue(YouTubeMovie.choices(Data(data.prefix(70)), watch: watch, height: 1080, limit: 200).isEmpty)
    }

    @MainActor
    func testShuffleSurvivesRefreshWithoutStaleContent() {
        let first = Clip(url: "https://example.org/1")
        var second = Clip(url: "https://example.org/2")
        let removed = Clip(url: "https://example.org/3")
        let added = Clip(url: "https://example.org/4")
        let order = [second.id, removed.id, first.id]
        second.title = "Edited on another device"
        let result = ClipStore.preservingOrder([added, first, second], ids: order)
        XCTAssertEqual(result.map(\.id), [second.id, first.id, added.id])
        XCTAssertEqual(result.first?.title, second.title)
        XCTAssertEqual(ClipStore.preservingOrder(result, ids: [first.id, second.id]).map(\.id), [first.id, second.id, added.id])
    }

    func testRecoveredPreviews() throws {
        XCTAssertEqual(PreviewContent.type(Data("%PDF-1.7".utf8))?.identifier, "com.adobe.pdf")
        XCTAssertEqual(PreviewContent.type(Data([0,0,0,20] + Array("ftypmp42".utf8)))?.identifier, "public.mpeg-4")
        XCTAssertEqual(PreviewContent.excerpt(Data("  Saved text  ".utf8)), "Saved text")
        XCTAssertNil(PreviewContent.excerpt(Data([0, 1, 255])))
        let plist = try PropertyListSerialization.data(fromPropertyList: ["$objects": ["$null", "https://example.org/art"]], format: .binary, options: 0)
        XCTAssertEqual(PreviewContent.excerpt(plist), "https://example.org/art")
        let original = ArchivedMedia(originalURL: "clipboard://file", encryptedFilename: "f", mimeType: "application/octet-stream", kind: .document, byteSize: 12, sha256: "123", filename: "data")
        let restored = PreviewContent.recovered(original, from: Data([0,0,0,20] + Array("ftypmp42".utf8)))
        XCTAssertEqual(restored.id, original.id)
        XCTAssertEqual(restored.kind, .video)
        XCTAssertEqual(original.kind, .document)
        XCTAssertEqual(PreviewContent.title(Clip(url: Clip.clipboardFileURL, title: "data", postText: "A useful title")), "A useful title")
        let address = try XCTUnwrap(URL(string: "https://example.org/private/page?token=hidden#test"))
        XCTAssertEqual(PreviewContent.iconURL(address)?.absoluteString, "https://example.org/favicon.ico")
        for name in ["https://localhost/", "https://127.0.0.1/", "https://other.local/", "https://me@example.org/"] {
            XCTAssertNil(PreviewContent.iconURL(try XCTUnwrap(URL(string: name))))
        }
    }

    func testWaterfallReservesSourceLine() {
        let engine = GalleryLayoutEngine(mode: .masonry, metrics: .init(targetSize: 200, spacing: 8, insets: 10, captionHeight: 0, listRowHeight: 72))
        let frames = engine.layout(aspectRatios: [0.5, 2], width: 220, footerHeights: [30, 0]).frames
        XCTAssertEqual(frames[0].height, 430)
        XCTAssertEqual(frames[1].minY, frames[0].maxY + 8)
        XCTAssertEqual(frames[1].height, 100)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mypins-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testVaultCryptoSealAndOpenRoundTrip() throws {
        let key = VaultCrypto.generateMasterKey()
        let secret = Data("secret post + @username + media bytes".utf8)
        let sealed = try VaultCrypto.seal(secret, using: key)

        XCTAssertNotEqual(sealed, secret)
        XCTAssertTrue(sealed.starts(with: Data("MYPINS".utf8)))

        let opened = try VaultCrypto.open(sealed, using: key)
        XCTAssertEqual(opened, secret)

        let wrongKey = VaultCrypto.generateMasterKey()
        XCTAssertThrowsError(try VaultCrypto.open(sealed, using: wrongKey))
    }

    func testEncryptedVaultSyncPassphraseCrossDeviceUnlock() async throws {
        let dir = try makeTempDir()
        let store1 = MemoryKeyStore()
        let vault1 = try EncryptedVault(vaultURL: dir, locationKind: .customFolder, keyStore: store1)
        try await vault1.configureSyncPassphrase("correct-horse-battery-staple")

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        let archivedMedia = try await vault1.storeMedia(
            data: pngHeader,
            originalURL: "https://example.com/pic.png",
            mimeType: "image/png"
        )
        let clip = Clip(
            url: "https://x.com/basicappleguy/status/123456",
            title: "Wallpaper Drop",
            postText: "New Mac wallpaper pack",
            uploaderHandle: "basicappleguy",
            platform: "x.com",
            media: [archivedMedia]
        )
        try await vault1.saveClip(clip)

        // Verify disk files are actually encrypted (no plaintext handle or URL in .clip.enc)
        let clipFile = dir.appendingPathComponent("clips/\(clip.id.uuidString).clip.enc")
        let onDisk = try Data(contentsOf: clipFile)
        XCTAssertFalse(String(decoding: onDisk, as: UTF8.self).contains("basicappleguy"))

        // Simulate a second Mac opening the synced vault without a saved key.
        let store2 = MemoryKeyStore()
        let vault2 = try EncryptedVault(vaultURL: dir, locationKind: .customFolder, keyStore: store2)
        let lockedInitially = await vault2.isUnlocked
        XCTAssertFalse(lockedInitially)

        do {
            let wrongKey = VaultCrypto.exportKeyBase64(VaultCrypto.generateMasterKey())
            try await vault2.unlockWithRecoveryKey(wrongKey)
            XCTFail("Expected wrongRecoveryKey")
        } catch EncryptedVaultError.wrongRecoveryKey {
            XCTAssertNil(try store2.loadKey())
        }

        do {
            try await vault2.unlockWithSyncPassphrase("wrong-pass")
            XCTFail("Expected wrongSyncPassphrase")
        } catch EncryptedVaultError.wrongSyncPassphrase {
            // expected
        }

        try await vault2.unlockWithSyncPassphrase("correct-horse-battery-staple")
        let unlockedAfter = await vault2.isUnlocked
        XCTAssertTrue(unlockedAfter)

        let loadedClips = try await vault2.loadAllClips()
        XCTAssertEqual(loadedClips.count, 1)
        XCTAssertEqual(loadedClips.first?.uploaderHandle, "@basicappleguy")

        let loadedMedia = try await vault2.loadMediaData(for: archivedMedia)
        XCTAssertEqual(loadedMedia, pngHeader)
    }

    func testCloudFolderResolutionAndCreation() throws {
        let root = try makeTempDir()
        let drive = root.appendingPathComponent("iCloud Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: false)
        let child = try CloudLibraryFolder.resolve(in: drive)
        XCTAssertEqual(child.lastPathComponent, "myPins")
        XCTAssertEqual(try CloudLibraryFolder.resolve(in: child), child)
        XCTAssertEqual(try CloudLibraryFolder.resolve(in: drive), child)
        XCTAssertFalse(CloudLibraryFolder.hasManifest(child))
        try Data().write(to: child.appendingPathComponent(".vault-meta.json.icloud"))
        XCTAssertTrue(CloudLibraryFolder.hasManifest(child))
        XCTAssertThrowsError(try CloudLibraryFolder.resolve(in: root))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("myPins"), withDestinationURL: drive)
        XCTAssertThrowsError(try CloudLibraryFolder.resolve(in: root))
    }

    func testPhoneTransferSkipsCloudOnlyFilesAndBackfillsMedia() async throws {
        let dir = try makeTempDir()
        let mac = dir.appendingPathComponent("Mac")
        let source = try EncryptedVault(vaultURL: mac, keyStore: MemoryKeyStore())
        let phone = try EncryptedVault(vaultURL: dir.appendingPathComponent("Phone"), keyStore: MemoryKeyStore())
        let bytes = Data("download later".utf8)
        let media = try await source.storeMedia(data: bytes, originalURL: "clipboard://photo", mimeType: "image/png")
        let clip = Clip(url: Clip.clipboardImageURL, media: [media])
        try await source.saveClip(clip)
        let file = mac.appendingPathComponent("media").appendingPathComponent(media.encryptedFilename)
        let stub = file.deletingLastPathComponent().appendingPathComponent("." + media.encryptedFilename + ".icloud")
        try FileManager.default.moveItem(at: file, to: stub)
        let pending = mac.appendingPathComponent("clips/.missing.clip.enc.icloud")
        try Data().write(to: pending)
        let offline = dir.appendingPathComponent("Offline")
        XCTAssertFalse(try EncryptedVault.mirror(from: mac, to: offline))
        XCTAssertTrue(FileManager.default.fileExists(atPath: offline.appendingPathComponent("clips/" + clip.id.uuidString + ".clip.enc").path))
        let pair = try await DevicePairing(in: dir)
        let complete = try await source.makePhoneSnapshot(for: pair.request, in: dir)
        XCTAssertFalse(complete)
        let received = try await phone.receivePhoneSnapshot(pair, in: dir)
        XCTAssertTrue(received)
        let first = try await phone.loadAllClips()
        XCTAssertEqual(first.map(\.id), [clip.id])
        _ = try await phone.editClip(id: clip.id) { $0.folder = "Keep my edit" }
        try FileManager.default.removeItem(at: pending)
        try FileManager.default.moveItem(at: stub, to: file)
        let retry = try await DevicePairing(in: dir)
        let second = try await source.makePhoneSnapshot(for: retry.request, in: dir)
        XCTAssertTrue(second)
        _ = try await phone.receivePhoneSnapshot(retry, in: dir)
        let updated = try await phone.loadAllClips()
        XCTAssertEqual(updated.first?.folder, "Keep my edit")
        let recovered = try await phone.loadMediaData(for: media)
        XCTAssertEqual(recovered, bytes)
    }

    func testPairedOfflineCopyAndEncryptedMirror() async throws {
        let dir = try makeTempDir()
        let mac = dir.appendingPathComponent("Mac")
        let offline = dir.appendingPathComponent("Offline")
        let source = try EncryptedVault(vaultURL: mac, keyStore: MemoryKeyStore())
        let phone = try EncryptedVault(vaultURL: dir.appendingPathComponent("Phone"), keyStore: MemoryKeyStore())
        let bytes = Data("private attachment".utf8)
        let media = try await source.storeMedia(data: bytes, originalURL: "clipboard://photo", mimeType: "image/png")
        let clip = Clip(url: Clip.clipboardImageURL, media: [media])
        try await source.saveClip(clip)
        var board = PinBoard()
        board.arrangeNew([clip.id])
        var arranged = board
        arranged.transform([clip.id], around: .zero, angle: 0.55)
        board.commit(arranged, changed: [clip.id], path: "Private study")
        try await source.saveBoard(board, changes: ["": [clip.id], "Private study": [clip.id]])
        let pair = try await DevicePairing(in: dir)
        try await source.makePhoneSnapshot(for: pair.request, in: dir)
        let sent = try await pair.approvedKey()
        let original = try await source.currentRecoveryKeyBase64()
        XCTAssertNotEqual(sent, original)
        let imported = try await phone.receivePhoneSnapshot(pair, in: dir)
        XCTAssertTrue(imported)
        let pins = try await phone.loadAllClips()
        XCTAssertEqual(pins.map(\.id), [clip.id])
        let attachment = try await phone.loadMediaData(for: media)
        XCTAssertEqual(attachment, bytes)
        let phoneBoard = try await phone.loadBoard()
        XCTAssertEqual(phoneBoard?.projected(into: "Private study"), arranged)
        try Data("ignore".utf8).write(to: mac.appendingPathComponent("private.request"))
        XCTAssertTrue(try EncryptedVault.mirror(from: mac, to: offline))
        let sealed = try Data(contentsOf: offline.appendingPathComponent("collection-layouts.enc"))
        XCTAssertNil(sealed.range(of: Data("Private study".utf8)))
        XCTAssertEqual(sealed, try Data(contentsOf: mac.appendingPathComponent("collection-layouts.enc")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: offline.appendingPathComponent("private.request").path))
        let file = offline.appendingPathComponent("media").appendingPathComponent(media.encryptedFilename)
        XCTAssertNil(try Data(contentsOf: file).range(of: bytes))
        try await source.deleteClip(clip)
        XCTAssertTrue(try EncryptedVault.mirror(from: mac, to: offline))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testDeviceLibraryImportsOnceAcrossKeysWithoutOverwritingCloudData() async throws {
        let root = try makeTempDir()
        let deviceURL = root.appendingPathComponent("Device")
        let deviceKey = MemoryKeyStore()
        let local = try EncryptedVault(vaultURL: deviceURL, keyStore: deviceKey)
        let bytes = Data("device attachment".utf8)
        let media = try await local.storeMedia(data: bytes, originalURL: "clipboard://photo", mimeType: "image/png")
        let clip = Clip(url: Clip.clipboardImageURL, media: [media], folder: "First launch")
        try await local.saveClip(clip)
        var layout = PinBoard()
        layout.arrangeNew([clip.id])
        layout.transform([clip.id], around: .zero, translation: CGSize(width: 46, height: 21))
        var scoped = layout
        scoped.transform([clip.id], around: .zero, scale: 1.5)
        layout.commit(scoped, changed: [clip.id], path: "First launch")
        try await local.saveBoard(layout, changes: ["": [clip.id], "First launch": [clip.id]])
        var line = InkStroke(pigment: .blue)
        line.append(CGPoint(x: 10, y: 40), width: 3)
        try await local.saveInk(InkEdit(added: [line], erased: []))
        let reopened = try EncryptedVault(vaultURL: deviceURL, keyStore: deviceKey, openExisting: true)
        let cloud = try EncryptedVault(vaultURL: root.appendingPathComponent("Cloud"), keyStore: MemoryKeyStore())
        try await cloud.importDeviceLibrary(from: reopened)
        let transferred = try await cloud.loadMediaData(for: media)
        XCTAssertEqual(transferred, bytes)
        let importedLayout = try await cloud.loadBoard()
        XCTAssertEqual(importedLayout, layout)
        _ = try await cloud.editClip(id: clip.id) { $0.folder = "Changed on Mac" }
        try await cloud.importDeviceLibrary(from: reopened)
        let pins = try await cloud.loadAllClips()
        XCTAssertEqual(pins.map(\.folder), ["Changed on Mac"])
        let strokes = try await cloud.loadInk()
        XCTAssertEqual(strokes, [line])
        let backup = try await local.loadAllClips()
        XCTAssertEqual(backup.first?.folder, "First launch")
    }

    func testIPhoneSyncPreservesLocalPinsAndMedia() async throws {
        let directory = try makeTempDir()
        let local = try EncryptedVault(vaultURL: directory.appendingPathComponent("Local"), keyStore: MemoryKeyStore())
        let content = Data("archived attachment".utf8)
        let media = try await local.storeMedia(data: content, originalURL: "https://example.com/file", mimeType: "text/plain")
        let original = Clip(url: "https://example.com/post", media: [media], folder: "Ideas")
        try await local.saveClip(original)
        var layout = PinBoard()
        layout.arrangeNew([original.id])
        layout.transform([original.id], around: .zero, translation: CGSize(width: -92, height: 431), scale: 2, angle: 0.5)
        layout.zoom(by: 4, at: CGPoint(x: 200, y: 300))
        try await local.saveBoard(layout, changed: [original.id])

        var pen = InkStroke(pigment: .violet)
        pen.append(CGPoint(x: -100, y: 400), width: 6)
        pen.append(CGPoint(x: 150, y: 200), width: 3)
        let ink = InkEdit(added: [pen], erased: [])
        try await local.saveInk(ink)
        let cloudURL = directory.appendingPathComponent("Cloud", isDirectory: true)
        let macKey = MemoryKeyStore()
        let code = try await local.prepareIPhoneSync(at: cloudURL, destinationKeyStore: macKey)
        let phoneKey = MemoryKeyStore()
        let phone = try EncryptedVault(vaultURL: cloudURL, keyStore: phoneKey, openExisting: true)
        let initiallyLocked = await !phone.isUnlocked
        XCTAssertTrue(initiallyLocked)
        do {
            try await phone.unlockWithRecoveryKey(VaultCrypto.exportKeyBase64(VaultCrypto.generateMasterKey()))
            XCTFail("An incorrect setup code must not unlock the vault")
        } catch EncryptedVaultError.wrongRecoveryKey {
            XCTAssertNil(try phoneKey.loadKey())
        }
        try await phone.unlockWithRecoveryKey(code)
        let drawing = try await phone.loadInk()
        XCTAssertEqual(drawing, [pen])
        let sealedInk = try Data(contentsOf: cloudURL.appendingPathComponent("ink/\(ink.id.uuidString).ink.enc"))
        XCTAssertNil(sealedInk.range(of: Data(pen.id.uuidString.utf8)))
        try await phone.saveInk(InkEdit(added: [], erased: [pen.id]))
        let sharedBoard = try await phone.loadBoard()
        XCTAssertEqual(sharedBoard?.placements, layout.placements)
        XCTAssertEqual(sharedBoard?.zoom, 1)
        XCTAssertEqual(sharedBoard?.origin, .zero)
        let encrypted = try Data(contentsOf: cloudURL.appendingPathComponent("canvas.enc"))
        XCTAssertNil(encrypted.range(of: Data(original.id.uuidString.utf8)))
        let shared = try await phone.loadAllClips()
        XCTAssertEqual(shared.map(\.id), [original.id])
        XCTAssertEqual(shared.first?.folder, "Ideas")
        let syncedMedia = try await phone.loadMediaData(for: media)
        XCTAssertEqual(syncedMedia, content)

        let newPin = Clip(url: "https://example.com/from-iphone")
        try await phone.saveClip(newPin)
        let mac = try EncryptedVault(vaultURL: cloudURL, keyStore: macKey, openExisting: true)
        let erasedInk = try await mac.loadInk()
        XCTAssertTrue(erasedInk.isEmpty)
        let macPins = try await mac.loadAllClips()
        XCTAssertEqual(Set(macPins.map(\.id)), [original.id, newPin.id])
        let backup = try await local.loadAllClips()
        XCTAssertEqual(backup.map(\.id), [original.id])

        do {
            _ = try await local.prepareIPhoneSync(at: cloudURL, destinationKeyStore: MemoryKeyStore())
            XCTFail("An existing vault must not be replaced")
        } catch EncryptedVaultError.iCloudVaultAlreadyExists {
            let preserved = try await mac.loadAllClips()
            XCTAssertEqual(Set(preserved.map(\.id)), [original.id, newPin.id])
        }
    }

    @MainActor
    func testLocalDefaultAndExplicitRecoveryOfAnOlderVault() async throws {
        let dir = try makeTempDir()
        let support = dir.appendingPathComponent("App Support", isDirectory: true)
        let legacyURL = dir.appendingPathComponent("Older Vault", isDirectory: true)
        let legacyStore = MemoryKeyStore()
        let legacyVault = try EncryptedVault(vaultURL: legacyURL, keyStore: legacyStore)
        let clip = Clip(url: "https://example.com/pin", title: "Existing pin")
        try await legacyVault.saveClip(clip)
        let legacyKey = try await legacyVault.currentRecoveryKeyBase64()

        let store = try ClipStore(appSupportDirectory: support, httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        XCTAssertTrue(store.isUnlocked)
        XCTAssertFalse(store.preferences.useICloudDrive)
        XCTAssertEqual(store.vaultStatus?.locationKind, .localFallback)
        let exportedKey = await store.exportRecoveryKey()
        let localKey = try XCTUnwrap(exportedKey)
        XCTAssertNotEqual(localKey, legacyKey)

        try store.openVault(at: legacyURL)
        await store.refreshStateFromVault()
        XCTAssertFalse(store.isUnlocked)
        XCTAssertTrue(store.clips.isEmpty)
        let acceptedWrongKey = await store.unlockWithRecoveryKey(localKey)
        XCTAssertFalse(acceptedWrongKey)
        let recovered = await store.unlockWithRecoveryKey(legacyKey)
        XCTAssertTrue(recovered)
        XCTAssertEqual(store.vaultStatus?.clipCount, 1)

        let reopened = try ClipStore(appSupportDirectory: support, httpClient: MockHTTPClient())
        await reopened.refreshStateFromVault()
        XCTAssertTrue(reopened.isUnlocked)
        XCTAssertEqual(reopened.vaultStatus?.clipCount, 1)

        try reopened.openVault(at: nil)
        await reopened.refreshStateFromVault()
        XCTAssertTrue(reopened.isUnlocked)
        XCTAssertTrue(reopened.clips.isEmpty)
        let reopenedKey = await reopened.exportRecoveryKey()
        XCTAssertEqual(reopenedKey, localKey)

        let fm = FileManager.default
        let keys = support.appendingPathComponent("Vault Keys", isDirectory: true)
        let directoryPermissions = try fm.attributesOfItem(atPath: keys.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(directoryPermissions?.intValue, 0o700)
        let files = try fm.contentsOfDirectory(at: keys, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        for file in files {
            let permissions = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(permissions?.intValue, 0o600)
        }
    }

    func testLegacyRecoveryVerifiesTheKeyAndSkipsFurtherReadsOnceUnlocked() async throws {
        let directory = try makeTempDir()
        let originalKey = VaultCrypto.generateMasterKey()
        let original = try EncryptedVault(vaultURL: directory, keyStore: MemoryKeyStore(initialKey: originalKey))
        let pin = Clip(url: "https://example.com/legacy", title: "Legacy pin")
        try await original.saveClip(pin)

        let localKeys = MemoryKeyStore()
        let vault = try EncryptedVault(vaultURL: directory, keyStore: localKeys)
        do {
            _ = try await vault.restoreLegacyKey(allowingInteraction: false) { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return VaultCrypto.generateMasterKey()
            }
            XCTFail("A key for another vault must be rejected.")
        } catch EncryptedVaultError.wrongRecoveryKey {
            XCTAssertNil(try localKeys.loadKey())
        }

        let recovered = try await vault.restoreLegacyKey(allowingInteraction: false) { allowInteraction in
            XCTAssertFalse(allowInteraction)
            return originalKey
        }
        XCTAssertTrue(recovered)

        let reopened = try EncryptedVault(vaultURL: directory, keyStore: localKeys)
        let alreadyUnlocked = try await reopened.restoreLegacyKey(allowingInteraction: false) { _ in
            XCTFail("A saved local key should avoid consulting Keychain.")
            return nil
        }
        XCTAssertTrue(alreadyUnlocked)
        let pins = try await reopened.loadAllClips()
        XCTAssertEqual(pins.map(\.id), [pin.id])
    }

    func testTouchIDKeyStaysProtectedDuringStartupAndRecovery() async throws {
        let directory = try makeTempDir()
        let vaultURL = directory.appendingPathComponent("Vault")
        let keyStore = LocalVaultKeyStore(directory: directory.appendingPathComponent("Keys"), vaultURL: vaultURL)
        let original = try EncryptedVault(vaultURL: vaultURL, keyStore: keyStore)
        let recoveryKey = try await original.currentRecoveryKeyBase64()
        // A fixture for the on-disk format. GitHub's virtual machines have no Touch ID sensor.
        let protectedKey = TouchIDVaultKey(
            enclaveKey: Data("device-bound representation".utf8),
            ephemeralPublicKey: Data("public key".utf8),
            sealedVaultKey: Data("ciphertext".utf8)
        )
        try keyStore.saveTouchIDKey(protectedKey)

        let lockedEmptyVault = try EncryptedVault(vaultURL: vaultURL, keyStore: keyStore)
        let initialStatus = await lockedEmptyVault.status(clipCount: 0, lastSyncedAt: nil)
        XCTAssertTrue(initialStatus.hasTouchIDKey)
        let isUnlocked = await lockedEmptyVault.isUnlocked
        XCTAssertFalse(isUnlocked)
        let legacyRecovered = try await lockedEmptyVault.restoreLegacyKey(allowingInteraction: false) { _ in
            XCTFail("A Touch ID vault should not consult the legacy Keychain.")
            return nil
        }
        XCTAssertFalse(legacyRecovered)

        let pin = Clip(url: "https://example.com/touch-id", title: "Protected pin")
        try await original.saveClip(pin)
        try await lockedEmptyVault.unlockWithRecoveryKey(recoveryKey)
        let pins = try await lockedEmptyVault.loadAllClips()
        XCTAssertEqual(pins.map(\.id), [pin.id])
        XCTAssertNil(try keyStore.loadKey())
        XCTAssertEqual(try keyStore.readTouchIDKey()?.sealedVaultKey, protectedKey.sealedVaultKey)
    }

    func testEnablingTouchIDOnlyReplacesTheExistingKeyAfterVerification() async throws {
        let directory = try makeTempDir()
        let vaultURL = directory.appendingPathComponent("Vault")
        let keyStore = LocalVaultKeyStore(directory: directory.appendingPathComponent("Keys"), vaultURL: vaultURL)
        let vault = try EncryptedVault(vaultURL: vaultURL, keyStore: keyStore)
        let originalKey = try XCTUnwrap(keyStore.loadKey())
        let pin = Clip(url: "https://example.com/existing", title: "Existing pin")
        try await vault.saveClip(pin)
        let protectedKey = TouchIDVaultKey(
            enclaveKey: Data("device-bound representation".utf8),
            ephemeralPublicKey: Data("public key".utf8),
            sealedVaultKey: Data("ciphertext".utf8)
        )

        do {
            try await vault.enableTouchID(wrap: { _ in protectedKey }, authenticate: { _ in
                VaultCrypto.generateMasterKey()
            })
            XCTFail("Verification must reject a different key.")
        } catch EncryptedVaultError.touchIDVerificationFailed {
            XCTAssertEqual(try keyStore.loadKey(), originalKey)
            XCTAssertNil(try keyStore.readTouchIDKey())
        }

        try await vault.enableTouchID(wrap: { key in
            XCTAssertEqual(key, originalKey)
            return protectedKey
        }, authenticate: { _ in originalKey })
        XCTAssertNil(try keyStore.loadKey())
        let reopened = try EncryptedVault(vaultURL: vaultURL, keyStore: keyStore)
        let status = await reopened.status(clipCount: 0, lastSyncedAt: nil)
        XCTAssertTrue(status.hasTouchIDKey)
        try await reopened.unlockWithRecoveryKey(VaultCrypto.exportKeyBase64(originalKey))
        let pins = try await reopened.loadAllClips()
        XCTAssertEqual(pins.map(\.id), [pin.id])
    }

    func testRememberingVaultVerifiesReplacementAndPreservesEncryption() async throws {
        let directory = try makeTempDir()
        let url = directory.appendingPathComponent("Vault")
        let keys = LocalVaultKeyStore(directory: directory.appendingPathComponent("Keys"), vaultURL: url)
        let vault = try EncryptedVault(vaultURL: url, keyStore: keys)
        let key = try XCTUnwrap(keys.loadKey())
        let original = TouchIDVaultKey(enclaveKey: Data([1]), ephemeralPublicKey: Data([2]), sealedVaultKey: Data([3]))
        try await vault.enableTouchID(wrap: { _ in original }, authenticate: { _ in key })
        let remembered = TouchIDVaultKey(enclaveKey: Data([4]), ephemeralPublicKey: Data([5]),
                                         sealedVaultKey: Data([6]), automatic: true)
        do {
            try await vault.rememberOnMac(wrap: { _ in remembered }, verify: { _ in VaultCrypto.generateMasterKey() })
            XCTFail("A different vault key cannot be accepted.")
        } catch EncryptedVaultError.touchIDVerificationFailed {
            XCTAssertEqual(try keys.readTouchIDKey()?.sealedVaultKey, original.sealedVaultKey)
        }
        try await vault.rememberOnMac(wrap: { _ in remembered }, verify: { _ in key })
        XCTAssertTrue(try keys.readTouchIDKey()?.automatic == true)
        XCTAssertNil(try keys.loadKey())
        try await vault.enableTouchID(wrap: { _ in original }, authenticate: { _ in key })
        XCTAssertEqual(try keys.readTouchIDKey()?.sealedVaultKey, original.sealedVaultKey)
    }

    func testBoardUpdatesPreserveHiddenCardsAndRejectCorruptData() async throws {
        let vault = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        let first = UUID(), second = UUID()
        var initial = PinBoard()
        initial.arrangeNew([first, second])
        try await vault.saveBoard(initial, changed: [first, second])
        var filtered = PinBoard()
        filtered.arrangeNew([first])
        filtered.transform([first], around: .zero, scale: 2)
        let saved = try await vault.saveBoard(filtered, changed: [first])
        XCTAssertEqual(saved.placements[second], initial.placements[second])
        XCTAssertEqual(saved.placements[first], filtered.placements[first])
        let url = await vault.vaultURL.appendingPathComponent("canvas.enc")
        let invalid = Data([1, 2, 3])
        try invalid.write(to: url)
        do {
            try await vault.saveBoard(initial, changed: [first])
            XCTFail("A damaged board must never be overwritten")
        } catch {
            XCTAssertEqual(try Data(contentsOf: url), invalid)
        }
    }

    func testPairedRequestSharesOnlyTheMatchingPublicKey() async throws {
        let dir = try makeTempDir()
        let proof = dir.appendingPathComponent("device")
        let phone = try await DevicePairing(in: dir)
        let other = try await DevicePairing(in: dir)
        try phone.publishRequest(in: proof)
        let verified = try await DeviceRequest.pending(in: proof)
        let pending = try await DeviceRequest.pending(in: dir)
        XCTAssertEqual(verified.map(\.id), [phone.request.id])
        let matches = pending.filter { $0.id == verified.first?.id }
        XCTAssertEqual(matches.map(\.id), [phone.request.id])
        let secret = Data(repeating: 1, count: 32).base64EncodedString()
        try await matches.first?.approve(secret)
        let unlocked = try await phone.approvedKey()
        let untouched = try await other.approvedKey()
        XCTAssertEqual(unlocked, secret)
        XCTAssertNil(untouched)
        try other.publishRequest(in: proof)
        let replaced = try await DeviceRequest.pending(in: proof)
        XCTAssertEqual(replaced.map(\.id), [other.request.id])
    }

    func testInfinityZoomKeepsPointerOnSameTile() {
        let pan = CGSize(width: -240, height: 60)
        let point = CGPoint(x: 120, y: 180)
        let next = EndlessTile.zoomOffset(pan, anchor: point, from: 120, to: 180)
        XCTAssertEqual(next, CGSize(width: -420, height: 0))
        XCTAssertEqual(EndlessTile.zoomOffset(next, anchor: point, from: 180, to: 120), pan)
    }

    func testInfinityFallsBackForSingleResultsAndAlternatesTwoPins() {
        let preferred = GalleryViewMode.infinity
        XCTAssertEqual([0, 1, 2, 1, 7].map { preferred.available(for: $0) }, [.grid, .grid, .infinity, .grid, .infinity])
        XCTAssertEqual(GalleryViewMode.list.available(for: 1), .list)
        let tiles = EndlessTile.visible(in: CGSize(width: 241, height: 241), offset: .zero, pitch: 120, count: 2)
        XCTAssertEqual(tiles.map(\.index), [0,1,0, 1,0,1, 0,1,0])
        let size = CGSize(width: 240, height: 240)
        XCTAssertEqual(EndlessTile.visible(in: size, offset: .zero, pitch: 120, count: 2).count, 4)
        let shifted = EndlessTile.visible(in: size, offset: CGSize(width: 1, height: -1), pitch: 120, count: 2)
        XCTAssertEqual(shifted.count, 9)
    }

    func testInfinityBoundsAndWrap() {
        let viewport = CGSize(width: 390, height: 820)
        for count in [0, 1, 2, 17, 100000] {
            let tiles = EndlessTile.visible(in: viewport, offset: CGSize(width: -25672, height: 33780), pitch: 120, count: count)
            XCTAssertEqual(tiles.isEmpty, count == 0)
            XCTAssertLessThan(tiles.count, 50)
            XCTAssertEqual(Set(tiles.map(\.id)).count, tiles.count)
            XCTAssertTrue(tiles.allSatisfy { (0..<count).contains($0.index) })
        }
    }

    @MainActor
    func testBrowserScreenshotChecksClipboardAndSavesOriginalSource() async throws {
        let image = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
        let data = try XCTUnwrap(CIContext().pngRepresentation(of: image, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()))
        let clipboard = "data:image/png;base64," + data.base64EncodedString()
        func request(_ value: String, page: String = "https://example.org/post?a=1&b=2") throws -> URL {
            var parts = URLComponents(string: "mypins://screenshot")!
            parts.queryItems = [URLQueryItem(name: "url", value: page),
                                URLQueryItem(name: "imageDigest", value: VaultCrypto.sha256Hex(Data(value.utf8)))]
            return try XCTUnwrap(parts.url)
        }
        let link = try request(clipboard)
        let capture = try ImportArguments.screenshot(link, clipboard: clipboard)
        XCTAssertEqual(capture.page.absoluteString, "https://example.org/post?a=1&b=2")
        XCTAssertEqual(capture.image.data, data)
        XCTAssertThrowsError(try ImportArguments.screenshot(link, clipboard: clipboard + "x"))
        XCTAssertThrowsError(try ImportArguments.screenshot(request(clipboard, page: "file:///tmp/file"), clipboard: clipboard))
        let bad = "data:image/png;base64," + Data("hello".utf8).base64EncodedString()
        XCTAssertThrowsError(try ImportArguments.screenshot(request(bad), clipboard: bad))
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let pin = await store.savePost(rawURL: Clip.clipboardImageURL, folder: "Design",
                                       attachedFile: capture.image, sourcePage: capture.page)
        XCTAssertEqual(pin?.sourceLinks, [capture.page.absoluteString])
        XCTAssertEqual(pin?.folder, "Design")
        let media = try XCTUnwrap(pin?.media.first)
        let recovered = try await store.loadDecryptedMediaBytes(for: media)
        XCTAssertEqual(recovered, data)
    }

    func testBrowserBatchRequiresMatchingClipboardAndValidURLs() throws {
        let links = (0..<180).map { "https://example.org/\($0)" }
        let bytes = try JSONEncoder().encode(links)
        let text = String(decoding: bytes, as: UTF8.self)
        let digest = VaultCrypto.sha256Hex(bytes)
        XCTAssertEqual(try ImportArguments.webBatch([links[0]], digest: digest, clipboard: text).count, 180)
        XCTAssertThrowsError(try ImportArguments.webBatch([links[1]], digest: digest, clipboard: text))
        XCTAssertThrowsError(try ImportArguments.webBatch([links[0]], digest: digest, clipboard: text + " "))
        XCTAssertThrowsError(try ImportArguments.webBatch(links + [links[0]], digest: nil, clipboard: nil))
        XCTAssertThrowsError(try ImportArguments.webBatch([links[0],"file:///tmp/a"], digest: nil, clipboard: nil))
    }

    func testImportArgumentsKeepFileAndWebRequestsSeparate() throws {
        let dir = try makeTempDir()
        let paths = ["first pin", "second"].map { dir.appendingPathComponent($0).path }
        for path in paths { try Data().write(to: URL(fileURLWithPath: path)) }
        XCTAssertEqual(try ImportArguments.resolve(["--add",paths.joined(separator: ",")]).map(\.path), paths)
        let single = dir.appendingPathComponent("one,two")
        try Data().write(to: single)
        XCTAssertEqual(try ImportArguments.resolve(["--add", single.path]), [single])
        let links = ["https://example.org/test?foo=1&url=2", "https://example.org/b#anchor"]
        let capture = try XCTUnwrap(ImportArguments.resolve(["--add"] + links).first)
        XCTAssertEqual(URLComponents(url: capture, resolvingAgainstBaseURL: false)?.queryItems?.compactMap(\.value), links)
        XCTAssertThrowsError(try ImportArguments.resolve(["--add", paths[0], links[0]]))
        XCTAssertThrowsError(try ImportArguments.resolve(["--add", "https://user@example.org"]))
        XCTAssertThrowsError(try ImportArguments.resolve(["--open", links[0]]))
        let id = UUID()
        XCTAssertEqual(try ImportArguments.resolve(["--open",id.uuidString]).first?.absoluteString, "mypins://item/" + id.uuidString)
    }

    func testBranchMovesAndRemovalPreservePins() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        let paths = try await vault.saveCollectionOrder(["Art/Ink", "Art/Paint", "Design", "Print", "Old/Ink"])
        XCTAssertThrowsError(try CollectionChange.move("Art/Ink").plan(["Art"], paths: paths))
        XCTAssertThrowsError(try CollectionChange.move("Old").plan(["Art/Ink"], paths: paths))
        XCTAssertThrowsError(try CollectionChange.rename("design").plan(["Art"], paths: paths))
        let reorder = try CollectionChange.before("Art").plan(["Print", "Design"], paths: paths)
        XCTAssertEqual(Array(reorder.order.prefix(3)), ["Design", "Print", "Art"])
        var item = Clip(url: "https://example.org/pin", folder: "Art/Ink")
        item.additionalFolders = ["Print", "Old/Ink"]
        try await vault.saveClip(item)
        let plan = try await vault.changeCollections(.move("Design"), selected: ["Art", "Art/Ink", "Print"])
        XCTAssertTrue(plan.order.contains("Design/Art/Paint"))
        XCTAssertFalse(plan.order.contains("Design/Ink"))
        _ = try await vault.changeCollections(.rename("Studio"), selected: ["Design"])
        let moved = try await vault.loadAllClips()
        XCTAssertEqual(moved.first?.paths, ["Studio/Art/Ink", "Studio/Print", "Old/Ink"])
        let index = try SearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite"))
        let extra = Clip(url: "https://example.org/other", folder: "Photos")
        try await index.replaceAll(with: moved + [extra, Clip(url: "https://example.org/third", folder: "Studio2")])
        let union = try await index.search(query: "", folders: ["Studio", "Old", "Photos"])
        XCTAssertEqual(Set(union.map(\.id)), [item.id, extra.id])
        XCTAssertEqual(union.count, 2)
        _ = try await vault.changeCollections(.archive, selected: ["Studio/Print"])
        _ = try await vault.changeCollections(.remove, selected: ["Studio"])
        let saved = try await vault.collectionOrder()
        XCTAssertEqual(saved, ["Old", "Old/Ink"])
        let pins = try await vault.loadAllClips()
        XCTAssertEqual(pins.first?.id, item.id)
        XCTAssertEqual(pins.first?.isArchived, true)
        XCTAssertEqual(pins.first?.paths, ["Old/Ink"])
    }

    func testInterfaceLanguageIsIndependentOfLibraryPreferences() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppLanguage.choice(in: defaults), .system)
        for language in AppLanguage.allCases where language != .system {
            defaults.set(language.rawValue, forKey: AppLanguage.key)
            XCTAssertEqual(AppLanguage.choice(in: defaults), language)
            XCTAssertEqual(language.locale.identifier, language.rawValue)
            XCTAssertFalse(language.name.isEmpty)
        }
        defaults.set("unsupported", forKey: AppLanguage.key)
        XCTAssertEqual(AppLanguage.choice(in: defaults), .system)
        XCTAssertEqual(ClipFilter.favorites.id, "Favorites")
        XCTAssertEqual(SortMode.smart.id, "Smart")
        XCTAssertEqual(GalleryViewMode.masonry.rawValue, "masonry")
    }

    func testKeyboardWalksVisibleSidebarSections() {
        let paths = ["Art", "Art/Ink", "Work"]
        XCTAssertEqual(SidebarRow.step(from: .filter(.all), down: false, sources: [], paths: paths), .filter(.all))
        XCTAssertEqual(SidebarRow.step(from: .filter(.trash), down: true, sources: [.x], paths: paths), .source(.x))
        XCTAssertEqual(SidebarRow.step(from: .source(.x), down: true, sources: [.x], paths: paths), .folder("Art"))
        XCTAssertEqual(SidebarRow.step(from: .folder("Art"), down: false, sources: [], paths: paths), .filter(.trash))
        XCTAssertEqual(SidebarRow.step(from: .folder("Art"), down: false, sources: [], paths: paths, extending: true), .folder("Art"))
        XCTAssertEqual(SidebarRow.step(from: .folder("Art"), down: true, sources: [], paths: paths, extending: true), .folder("Art/Ink"))
        XCTAssertEqual(SidebarRow.step(from: .filter(.all), down: true, sources: [], paths: []), .filter(.inbox))
    }

    func testSidebarKindsAgreeWithSearch() async throws {
        let index = try SearchIndex(databaseURL: makeTempDir().appendingPathComponent("index.sqlite"))
        var color = Clip(url: Clip.clipboardFileURL, folder: "Art")
        color.visual = VisualInfo(text: "", labels: ["color"], colors: ["0077FF"], width: 512, height: 512)
        var deleted = Clip(url: Clip.clipboardFileURL)
        deleted.visual = color.visual
        deleted.trashedAt = Date()
        let note = Clip(url: Clip.clipboardTextURL)
        let link = Clip(url: "https://example.org/page")
        var archived = Clip(url: "https://example.org/archived")
        archived.isArchived = true
        let pins = [color, deleted, note, link, archived, Clip(url: Clip.clipboardImageURL), Clip(url: Clip.clipboardFileURL)]
        try await index.replaceAll(with: pins)
        let counts = SidebarCounts(pins)
        let expected: [ClipFilter: UUID] = [.colors: color.id, .links: link.id, .notes: note.id]
        for (filter, id) in expected {
            let matches = try await index.search(query: "", filter: filter)
            XCTAssertEqual(matches.map(\.id), [id])
            XCTAssertEqual(counts.filters[filter], 1)
        }
        let outside = try await index.search(query: "", filter: .colors, folder: "Other")
        XCTAssertTrue(outside.isEmpty)
    }

    func testNestedCollectionsInboxAndEncryptedOrder() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        let order = try await vault.saveCollectionOrder(["Art/Sketch", "Art/Color", "Design", "Design"])
        XCTAssertEqual(order, ["Art", "Art/Sketch", "Art/Color", "Design"])
        XCTAssertEqual(CollectionTree.moving("Art", onto: "Design", in: order), ["Design", "Art", "Art/Sketch", "Art/Color"])
        let saved = try await vault.collectionOrder()
        XCTAssertEqual(saved, order)
        let bytes = try Data(contentsOf: dir.appendingPathComponent("collections.enc"))
        XCTAssertNil(bytes.range(of: Data("Art/Sketch".utf8)))
        let index = try SearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite"))
        let inbox = Clip(url: "https://example.com")
        let child = Clip(url: "https://example.com/art", folder: "Art/Sketch")
        try await index.replaceAll(with: [inbox, child, Clip(url: "https://example.com/other", folder: "Artist")])
        let art = try await index.search(query: "", folder: "Art")
        let free = try await index.search(query: "", filter: .inbox)
        XCTAssertEqual(art.map(\.id), [child.id])
        XCTAssertEqual(free.map(\.id), [inbox.id])
    }

    @MainActor
    func testGalleryAndSidebarFolderDestinations() async throws {
        let root = try makeTempDir().appendingPathComponent("Art", isDirectory: true)
        let nested = root.appendingPathComponent("Sketches", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("idea.md")
        try Data("First".utf8).write(to: file)
        let store = try ClipStore(appSupportDirectory: makeTempDir(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        var counts = [Int]()
        let gallery = try await store.importFolder(root, destination: "Inbox Art", asCollection: false) { n, _ in counts.append(n) }
        XCTAssertEqual(gallery.saved, 1)
        XCTAssertEqual(counts, [1])
        XCTAssertTrue(store.recentClips.contains { $0.folder == "Inbox Art" })
        try Data("Second".utf8).write(to: file)
        let sidebar = try await store.importFolder(root, destination: nil, asCollection: true) { _, _ in }
        XCTAssertEqual(sidebar.saved, 1)
        XCTAssertTrue(store.recentClips.contains { $0.folder == "Art/Sketches" })
        XCTAssertTrue(store.folders.contains("Art"))
        XCTAssertEqual(try Data(contentsOf: file), Data("Second".utf8))
    }

    func testReferenceFolderInventoryMovesAndUndo() throws {
        let root = try makeTempDir()
        let files = ReferenceFiles(root: root)
        let top = try files.create("Design", under: nil)
        let child = try files.create("Sketches", under: top)
        XCTAssertEqual(child, "Design/Sketches")
        let inventory = try ReferenceItem.inventory(root)
        XCTAssertTrue(inventory.acceptsChanges)
        XCTAssertEqual(inventory.folders, [top, child])
        let source = root.appendingPathComponent("cover.md")
        let original = Data("sample".utf8)
        try original.write(to: source)
        let item = try XCTUnwrap(ReferenceItem.scan(root).first)
        let move = try files.move(item, into: child)
        XCTAssertEqual(try Data(contentsOf: move.to), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let moved = try XCTUnwrap(ReferenceItem.scan(root).first)
        XCTAssertEqual(moved.folders, [child])
        let rename = try files.move(moved, into: child, rename: "Thumbnail")
        XCTAssertEqual(rename.to.lastPathComponent, "Thumbnail.md")
        try files.undo(rename)
        try Data("collision".utf8).write(to: source)
        XCTAssertThrowsError(try files.undo(move))
        XCTAssertEqual(try Data(contentsOf: source), Data("collision".utf8))
        try FileManager.default.removeItem(at: source)
        try files.undo(move)
        XCTAssertEqual(try Data(contentsOf: source), original)
        let copy = try ReferenceItem.copy(source, to: files.directory(child))
        XCTAssertEqual(copy.path, move.to.path)
        XCTAssertThrowsError(try files.move(item, into: child))
        XCTAssertThrowsError(try files.move(item, into: nil, rename: "other/name"))
    }

    func testReferenceFolderRejectsEscapesReplacementsAndEagle() throws {
        let root = try makeTempDir()
        let other = try makeTempDir()
        let files = ReferenceFiles(root: root)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: other)
        for path in ["alias", "..", "a/b", ".hidden", " ", "Test.library", "Test.info", "/tmp"] {
            XCTAssertThrowsError(try files.create("child", under: path))
        }
        XCTAssertFalse(fm.fileExists(atPath: other.appendingPathComponent("child").path))
        let original = root.appendingPathComponent("first.txt")
        try Data("first".utf8).write(to: original)
        let item = try XCTUnwrap(ReferenceItem.scan(root).first)
        let moved = try files.move(item, into: nil, rename: "second")
        try fm.moveItem(at: moved.to, to: root.appendingPathComponent("third.txt"))
        try Data("replacement".utf8).write(to: moved.to)
        XCTAssertThrowsError(try files.undo(moved))
        XCTAssertFalse(fm.fileExists(atPath: original.path))
        try Data("{}".utf8).write(to: root.appendingPathComponent("metadata.json"))
        XCTAssertThrowsError(try files.create("child", under: nil))
    }

    func testGIFStillUsesTheDisplayedFrameAtOriginalResolution() async throws {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 2, nil))
        for red in [0.0, 1.0] {
            let canvas = try XCTUnwrap(CGContext(data: nil, width: 2600, height: 20, bitsPerComponent: 8,
                                                 bytesPerRow: 10400, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            canvas.setFillColor(red: red, green: 0.5, blue: 0.1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 2600, height: 20))
            CGImageDestinationAddImage(destination, try XCTUnwrap(canvas.makeImage()), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let frames = try XCTUnwrap(GIFFrames(data as Data))
        _ = await frames.next()
        let decoded = await frames.next()
        let displayed = try XCTUnwrap(decoded)
        XCTAssertEqual(displayed.index, 1)
        XCTAssertLessThan(displayed.image.width, 2600)
        let image = try await frames.originalFrame(at: displayed.index)
        XCTAssertEqual(image.width, 2600)
        XCTAssertEqual(image.height, 20)
        let hovered = try await frames.originalFrame(at: CGFloat(0.75))
        let captured = try MovieStill.png(hovered)
        XCTAssertEqual(captured, try MovieStill.png(image))
    }

    @MainActor
    func testSavedStillRetainsSourceMetadataWhenReusingAttachment() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let sourceURL = "https://example.com/reference"
        let captured = await store.savePost(rawURL: sourceURL, tags: ["lighting"], folder: "Art",
                                            importedCollections: ["Color"], captureChoice: .link)
        let source = try XCTUnwrap(captured)
        let root = try XCTUnwrap(store.vaultStatus?.vaultURL)
        let pixels = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVQIHWP4/x8AAwMCAO+aK2sAAAAASUVORK5CYII="))
        let frame = PinAttachment(data: pixels, mimeType: "image/png", filename: "Frame.png")
        let existing = await store.savePost(rawURL: Clip.clipboardImageURL, folder: "Existing", attachedFile: frame)
        let before = try XCTUnwrap(existing)
        store.appearance.set(true, forKey: "reuseLocalFiles")
        let saved = await store.saveMediaStill(frame, from: source.id, in: root)
        XCTAssertEqual(saved?.id, before.id)
        XCTAssertEqual(saved?.paths, ["Existing", "Art", "Color"])
        XCTAssertEqual(saved?.tags, ["lighting"])
        XCTAssertEqual(saved?.sourceLinks, [sourceURL])
        let skipped = await store.saveMediaStill(frame, from: source.id, in: root.appendingPathComponent("other"))
        XCTAssertNil(skipped)
    }

    @MainActor
    func testPhotoCreationDatesHonorCameraOffsetAndHaveStableFallback() async throws {
        let formatter = ISO8601DateFormatter()
        let timestamp = "2026:01:02 15:20:00"
        XCTAssertEqual(PinAttachment.photoDate(original: timestamp, offset: "+05:30"),
                       formatter.date(from: "2026-01-02T09:50:00Z"))
        XCTAssertEqual(PinAttachment.photoDate(original: timestamp, offset: "-04:00"),
                       formatter.date(from: "2026-01-02T19:20:00Z"))
        let noOffset = formatter.date(from: "2026-01-02T15:20:00Z")
        XCTAssertEqual(PinAttachment.photoDate(original: timestamp, offset: nil), noOffset)
        XCTAssertEqual(PinAttachment.photoDate(original: timestamp, offset: "+99:00"), noOffset)
        XCTAssertNil(PinAttachment.photoDate(original: "2026:02:30 15:20:00", offset: "+02:00"))

        let canvas = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                             bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
        let camera = [kCGImagePropertyExifDateTimeOriginal as String: timestamp, kCGImagePropertyExifOffsetTimeOriginal as String: "+05:30"]
        CGImageDestinationAddImage(writer, try XCTUnwrap(canvas.makeImage()), [
            kCGImagePropertyExifDictionary as String: camera
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let pin = await store.savePost(rawURL: Clip.clipboardFileURL, attachedImageData: bytes as Data, attachedImageMime: "image/jpeg")
        let imported = try XCTUnwrap(pin)
        let date = formatter.date(from: "2026-01-02T09:50:00Z")
        XCTAssertEqual(imported.creationDate, date)
        await store.editClip(id: imported.id) { pin in
            pin.visual = VisualInfo(text: "Existing OCR", labels: ["camera"], colors: [], width: 32, height: 32)
            pin.media[0].createdAt = nil
        }
        let old = await store.linkedPin(imported.id)
        let outdated = try XCTUnwrap(old)
        XCTAssertNil(outdated.visual?.capturedAt)
        let previousUndo = store.undoTitle
        try await store.backfillPhotoDates([outdated])
        let revised = await store.linkedPin(imported.id)
        XCTAssertEqual(revised?.creationDate, date)
        XCTAssertEqual(revised?.visual?.text, "Existing OCR")
        XCTAssertEqual(store.undoTitle, previousUndo)
    }

    @MainActor
    func testImportedAttachmentKeepsDateAndCollectionMemberships() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let attachment = PinAttachment(data: Data("reference".utf8), mimeType: "text/plain", kind: .document, filename: "reference.txt")
        let clip = await store.savePost(rawURL: Clip.clipboardFileURL, folder: "Art/Ink", attachedFile: attachment,
                                        importedAt: date, importedCollections: ["Art/Ink", "Design", "Design"])
        XCTAssertEqual(clip?.savedAt, date)
        XCTAssertEqual(clip?.paths, ["Art/Ink", "Design"])
        XCTAssertEqual(CollectionTree.children(of: "Art", in: ["Art", "Art/Ink", "Art/Ink/Red", "Art/Photo", "Article"]), ["Art/Ink", "Art/Photo"])
    }

    @MainActor
    func testReimportRepairsOnlyAnUnambiguousAddDateAndCanUndo() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        store.appearance.set(false, forKey: "reuseLocalFiles")
        let attachment = PinAttachment(data: Data("reference".utf8), mimeType: "text/plain", kind: .document, filename: "reference.txt")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let first = await store.savePost(rawURL: Clip.clipboardFileURL, tags: ["keep"], folder: "Art", attachedFile: attachment)
        let pin = try XCTUnwrap(first)
        await store.editClip(id: pin.id) { $0.notes = "Keep my annotation" }
        let result = await store.savePost(rawURL: Clip.clipboardFileURL, tags: ["import"], folder: "Art",
                                          attachedFile: attachment, importedAt: date)
        XCTAssertEqual(result?.id, pin.id)
        XCTAssertEqual(result?.savedAt, date)
        XCTAssertEqual(result?.notes, "Keep my annotation")
        XCTAssertEqual(result?.tags, ["keep"])
        XCTAssertEqual(store.clips.count, 1)
        await store.replayHistory(redo: false)
        XCTAssertEqual(store.clips.first?.savedAt, pin.savedAt)
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.clips.first?.savedAt, date)
        let second = await store.savePost(rawURL: Clip.clipboardFileURL, folder: "Art", attachedFile: attachment)
        let duplicate = try XCTUnwrap(second)
        let otherDate = date.addingTimeInterval(-3600)
        let ambiguous = await store.savePost(rawURL: Clip.clipboardFileURL, folder: "Art",
                                             attachedFile: attachment, importedAt: otherDate)
        XCTAssertNotEqual(ambiguous?.id, pin.id)
        XCTAssertNotEqual(ambiguous?.id, duplicate.id)
        XCTAssertEqual(store.clips.first(where: { $0.id == pin.id })?.savedAt, date)
        XCTAssertEqual(store.clips.first(where: { $0.id == duplicate.id })?.savedAt, duplicate.savedAt)
    }

    func testReadOnlyEagleReferences() throws {
        let root = try makeTempDir().appendingPathComponent("Ideas.library")
        let dir = root.appendingPathComponent("images/test.info")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"folders":[{"id":"a","name":"Art","children":[{"id":"b","name":"Ink"}]}]}"#.utf8)
            .write(to: root.appendingPathComponent("metadata.json"))
        try Data(#"{"name":"Original","folders":["b"],"tags":["night"],"btime":1712659931264}"#.utf8)
            .write(to: dir.appendingPathComponent("metadata.json"))
        for file in ["original.jpg", "original_thumbnail.png"] { try Data().write(to: dir.appendingPathComponent(file)) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("alias.jpg"), withDestinationURL: dir.appendingPathComponent("original.jpg"))
        let result = try ReferenceItem.scan(root)
        XCTAssertEqual(result.map(\.title), ["Original"])
        XCTAssertEqual(result.first?.folders, ["Art/Ink"])
        XCTAssertEqual(result.first?.tags, ["night"])
        XCTAssertEqual(result.first?.addedAt, Date(timeIntervalSince1970: 1712659931.264))
        XCTAssertEqual(result.first?.id.lastPathComponent, "original.jpg")
    }

    @MainActor
    func testGalleryMemoryAndMarqueeEdges() {
        let memory = GalleryMemory()
        let viewport = GalleryMemory.InfinityViewport(pan: CGSize(width: 231, height: -28), scale: 1.35)
        let references = GalleryScope(folders: ["References"])
        let inbox = GalleryScope(filter: .inbox)
        memory.rememberInfinity(viewport, in: references)
        XCTAssertEqual(memory.infinityViewport(in: references), viewport)
        XCTAssertEqual(memory.infinityViewport(in: inbox), .init())
        memory.clear()
        XCTAssertEqual(memory.infinityViewport(in: references), .init())

        let first = Clip(url: "https://example.org/a")
        let second = Clip(url: "https://example.org/b")
        let pins = [first,second]
        let scope = GalleryScope(folders: ["A","B"])
        memory.remember(second.id, in: scope)
        XCTAssertEqual(memory.anchor(in: GalleryScope(folders: ["B","A"]), pins: pins), second.id)
        XCTAssertEqual(memory.anchor(in: GalleryScope(folders: ["A"]), pins: pins), first.id)
        XCTAssertEqual(memory.anchor(in: scope, pins: [first]), first.id)
        memory.clear()
        XCTAssertEqual(memory.anchor(in: scope, pins: pins), first.id)
        XCTAssertEqual(GalleryNavigation.edgeStep(250, height: 500), 0)
        XCTAssertLessThan(GalleryNavigation.edgeStep(10, height: 500), 0)
        XCTAssertGreaterThan(GalleryNavigation.edgeStep(490, height: 500), 0)
        XCTAssertEqual(GalleryNavigation.edgeStep(1000, height: 500), 32)
    }

    func testGalleryDetailsUseAvailableMetadata() {
        var pin = Clip(url: Clip.clipboardTextURL)
        XCTAssertNil(CaptionDetail.dimensions.text(for: pin))
        XCTAssertNil(CaptionDetail.source.text(for: pin))
        XCTAssertNil(CaptionDetail.size.text(for: pin))
        pin.tags = ["Art","Photo"]
        XCTAssertEqual(CaptionDetail.tags.text(for: pin), "Art · Photo")
        pin.sourceLinks = ["https://instagram.com/p/123"]
        XCTAssertEqual(CaptionDetail.source.text(for: pin), "Instagram")
        pin.visual = VisualInfo(text: "", labels: [], colors: [], width: 320, height: 180)
        XCTAssertEqual(CaptionDetail.dimensions.text(for: pin), "320 × 180")
    }

    func testSidebarCountsDistinctPinsAndRecognizesOriginalSources() {
        var post = Clip(url: "https://cdn.example.org/picture.jpg")
        post.sourceLinks = ["https://mobile.twitter.com/person/status/123"]
        post.folder = "Art/Photo"
        post.additionalFolders = ["Art/Design", "Other"]
        post.tags = ["Photo", "photo"]
        post.isFavorite = true
        let unrelated = Clip(url: "https://notx.com/a")
        var old = Clip(url: "https://instagram.com/p/1")
        old.isArchived = true
        old.tags = ["Photo"]
        var deleted = Clip(url: "https://x.com/person/status/1")
        deleted.trashedAt = Date()
        deleted.tags = ["Photo"]
        let counts = SidebarCounts([post,unrelated,old,deleted])
        XCTAssertEqual(counts.paths, ["Art":1,"Art/Photo":1,"Art/Design":1,"Other":1])
        XCTAssertEqual(counts.filters, [.all:2,.inbox:1,.favorites:1,.links:2,.archived:1,.trash:1])
        XCTAssertEqual(counts.sources, [.x:1])
        XCTAssertEqual(counts.tags, ["photo":1])
        XCTAssertEqual(counts.tagNames, ["photo":"Photo"])
        let results = LibraryQuery("source:x").apply([post,unrelated], folder: nil, filter: .all, sort: .newest, limit: 50)
        XCTAssertEqual(results.map(\.id), [post.id])
    }

    func testHistoryMergesOnlyEditedFieldsAndPreflightsBatches() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        let a = Clip(url: "https://example.org/a")
        let b = Clip(url: "https://example.org/b")
        try await vault.saveClip(a)
        try await vault.saveClip(b)
        let add = LibraryEdit(title: "Add", pins: [.added(a)])
        let trashed = try await vault.replay(add, redo: false)
        XCTAssertNotNil(trashed.first?.trashedAt)
        let restored = try await vault.replay(add, redo: true)
        XCTAssertNil(restored.first?.trashedAt)
        let first = try await vault.recordedEdit(id: a.id) { $0.tags = ["blue"] }
        let second = try await vault.recordedEdit(id: b.id) { $0.tags = ["blue"] }
        let batch = LibraryEdit(title: "Tags", pins: try [XCTUnwrap(first),XCTUnwrap(second)])
        _ = try await vault.editClip(id: b.id) { $0.notes = "From another device" }
        let reverted = try await vault.replay(batch, redo: false)
        XCTAssertEqual(reverted.last?.notes, "From another device")
        XCTAssertTrue(reverted.allSatisfy { $0.tags.isEmpty })
        _ = try await vault.replay(batch, redo: true)
        _ = try await vault.editClip(id: b.id) { $0.tags = ["green"] }
        do {
            _ = try await vault.replay(batch, redo: false)
            XCTFail("Conflicting edits must be preserved")
        } catch PinEdit.Conflict.changed {}
        let all = try await vault.loadAllClips()
        XCTAssertEqual(all.first { $0.id == a.id }?.tags, ["blue"])
        XCTAssertEqual(all.first { $0.id == b.id }?.tags, ["green"])
        let order = try await vault.saveCollectionOrder(["First", "Second"])
        let plan = try await vault.changeCollections(.rename("Last"), selected: ["Second"])
        let edit = try XCTUnwrap(plan.history)
        _ = try await vault.replay(edit, redo: false)
        let undone = try await vault.collectionOrder()
        XCTAssertEqual(undone, order)
        _ = try await vault.replay(edit, redo: true)
        let redone = try await vault.collectionOrder()
        XCTAssertEqual(redone, ["First","Last"])
    }

    func testEncryptedTagFoldersGroupWithoutRenaming() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        let name = "Summer mood"
        _ = try await vault.editTagFolders(.create(name))
        _ = try await vault.editTagFolders(.move("Blue",name))
        _ = try await vault.editTagFolders(.move("Sky",name))
        let saved = try await vault.tagFolders()
        let data = try Data(contentsOf: dir.appendingPathComponent("tag-folders.enc"))
        XCTAssertNil(data.range(of: Data(name.utf8)))
        var a = Clip(url: "https://example.org/a")
        a.tags = ["blue","Sky"]
        var b = Clip(url: "https://example.org/b")
        b.tags = ["BLUE"]
        let pins = [a,b,Clip(url: "https://example.org/c")]
        let counts = TagCounts(pins)
        XCTAssertEqual(counts.count(saved.groups[name] ?? []), 2)
        let index = try SearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite"))
        try await index.replaceAll(with: pins)
        let hits = try await index.search(query: TagFolders.query(name, group: true), tagGroups: saved.groups)
        XCTAssertEqual(Set(hits.map(\.id)), [a.id,b.id])
        let dissolved = try await vault.editTagFolders(.dissolve(name))
        XCTAssertTrue(dissolved.groups.isEmpty)
        let unchanged = try await index.search(query: "tag:Blue")
        XCTAssertEqual(unchanged.count, 2)
    }

    func testLegacyRootWritePreservesCollectionLayoutFile() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        var root = PinBoard()
        let id = UUID()
        root.arrangeNew([id])
        try await vault.saveBoard(root, changed: [id])
        let oldRoot = try Data(contentsOf: dir.appendingPathComponent("canvas.enc"))
        var variant = root
        variant.transform([id], around: .zero, scale: 1.7)
        var board = root
        board.commit(variant, changed: [id], path: "Study")
        try await vault.saveBoard(board, changes: ["Study": [id]])
        let url = dir.appendingPathComponent("collection-layouts.enc")
        let scopedBytes = try Data(contentsOf: url)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("canvas.enc")), oldRoot)
        root.transform([id], around: .zero, scale: 2)
        try await vault.saveBoard(root, changed: [id])
        XCTAssertEqual(try Data(contentsOf: url), scopedBytes)
        let read = try await vault.loadBoard()
        XCTAssertEqual(read?.projected(into: nil), root)
        XCTAssertEqual(read?.projected(into: "Study"), variant)
        let corrupt = Data([0, 1, 2])
        try corrupt.write(to: url)
        do {
            try await vault.saveBoard(board, changes: ["Study": [id]])
            XCTFail("Invalid layout ciphertext must not be overwritten")
        } catch {
            XCTAssertEqual(try Data(contentsOf: url), corrupt)
        }
    }

    func testCanvasCopiesShareOnePinAndRemovalSurvivesStaleEdits() async throws {
        let dir = try makeTempDir()
        let keys = MemoryKeyStore()
        let mac = try EncryptedVault(vaultURL: dir, keyStore: keys)
        let pin = Clip(url: "https://example.org/reference", folder: "Art")
        let rootCopy = UUID(), collectionCopy = UUID()
        try await mac.saveClip(pin)
        var root = PinBoard()
        root.arrangeNew([pin.id])
        XCTAssertTrue(root.duplicatePlacement(pin.id, as: rootCopy))
        try await mac.saveBoard(root, changed: [pin.id, rootCopy])
        var collection = root.projected(into: "Art")
        XCTAssertNil(collection.placements[rootCopy])
        XCTAssertTrue(collection.duplicatePlacement(pin.id, as: collectionCopy))
        root.commit(collection, changed: [collectionCopy], path: "Art")
        try await mac.saveBoard(root, changes: ["Art": [collectionCopy]])

        let phone = try EncryptedVault(vaultURL: dir, keyStore: keys, openExisting: true)
        let loaded = try await phone.loadBoard()
        var stale = try XCTUnwrap(loaded)
        XCTAssertEqual(stale.projected(into: nil).placements[rootCopy]?.sourcePin, pin.id)
        XCTAssertNil(stale.projected(into: nil).placements[collectionCopy])
        XCTAssertEqual(stale.projected(into: "Art").placements[collectionCopy]?.sourcePin, pin.id)

        XCTAssertTrue(collection.removeDuplicate(collectionCopy))
        XCTAssertFalse(collection.removeDuplicate(pin.id))
        root.commit(collection, changed: [collectionCopy], path: "Art")
        try await mac.saveBoard(root, changes: ["Art": [collectionCopy]])

        var moved = stale.projected(into: "Art")
        moved.transform([collectionCopy], around: .zero, translation: CGSize(width: 120, height: 60))
        stale.commit(moved, changed: [collectionCopy], path: "Art")
        let merged = try await phone.saveBoard(stale, changes: ["Art": [collectionCopy]])
        XCTAssertEqual(merged.projected(into: "Art").placements[collectionCopy]?.removed, true)
        XCTAssertEqual(merged.projected(into: nil).placements[pin.id], root.placements[pin.id])
        let pins = try await phone.loadAllClips()
        XCTAssertEqual(pins.map(\.id), [pin.id])
    }

    func testCollectionBoardsDuplicateNestedLayoutsAndMergeStaleEdits() async throws {
        let dir = try makeTempDir()
        let keys = MemoryKeyStore()
        let mac = try EncryptedVault(vaultURL: dir, keyStore: keys)
        let pin = Clip(url: "https://example.org/reference", folder: "Art/Study")
        let id = pin.id
        try await mac.saveClip(pin)
        var root = PinBoard()
        root.arrangeNew([id])
        try await mac.saveBoard(root, changed: [id])
        let oldData = try JSONEncoder().encode(root)
        XCTAssertFalse(String(decoding: oldData, as: UTF8.self).contains("collectionLayouts"))
        var legacy = try JSONDecoder().decode(PinBoard.self, from: oldData)
        var child = legacy.projected(into: "Art/Study")
        child.transform([id], around: .zero, translation: CGSize(width: 50, height: 27), scale: 2, angle: 0.5)
        legacy.commit(child, changed: [id], path: "Art/Study")
        try await mac.saveBoard(legacy, changes: ["Art/Study": [id]])
        let plan = try await mac.changeCollections(.duplicate, selected: ["Art"])
        let history = try XCTUnwrap(plan.history)
        _ = try await mac.replay(history, redo: false)
        let restored = try await mac.loadBoard()
        XCTAssertEqual(restored, legacy)
        _ = try await mac.replay(history, redo: true)

        let phone = try EncryptedVault(vaultURL: dir, keyStore: keys)
        let read = try await phone.loadBoard()
        var stale = try XCTUnwrap(read)
        XCTAssertEqual(stale.projected(into: "Art Copy/Study"), child)
        XCTAssertEqual(stale.projected(into: "Art Copy"), root)
        var original = stale
        var moved = child
        moved.transform([id], around: .zero, scale: 0.7)
        original.commit(moved, changed: [id], path: "Art/Study")
        try await mac.saveBoard(original, changes: ["Art/Study": [id]])
        var copy = child
        copy.transform([id], around: .zero, angle: 0.9)
        stale.commit(copy, changed: [id], path: "Art Copy/Study")
        let result = try await phone.saveBoard(stale, changes: ["Art Copy/Study": [id]])
        XCTAssertEqual(result.projected(into: "Art/Study"), moved)
        XCTAssertEqual(result.projected(into: "Art Copy/Study"), copy)
        XCTAssertEqual(result.projected(into: nil), root)
        do {
            _ = try await mac.replay(history, redo: false)
            XCTFail("Undo must preserve subsequent edits to a copied layout")
        } catch PinEdit.Conflict.changed {}
        let renamed = try await mac.changeCollections(.rename("Sketch"), selected: ["Art Copy"])
        let current = try await phone.loadBoard()
        XCTAssertEqual(current?.projected(into: "Sketch/Study"), copy)
        XCTAssertNil(current?.collectionLayouts?["Art Copy/Study"])
        _ = try await mac.replay(XCTUnwrap(renamed.history), redo: false)
        let removed = try await mac.changeCollections(.remove, selected: ["Art Copy"])
        let clean = try await phone.loadBoard()
        XCTAssertNil(clean?.collectionLayouts?["Art Copy/Study"])
        _ = try await mac.replay(XCTUnwrap(removed.history), redo: false)
        let final = try await phone.loadBoard()
        XCTAssertEqual(final, result)
    }

    func testDuplicateFolderKeepsOnePinAndAllExistingMemberships() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        _ = try await vault.saveCollectionOrder(["A/Art/Ink","A/Art Copy","B"])
        var pin = Clip(url: "https://example.org/a", folder: "A/Art/Ink")
        pin.additionalFolders = ["B"]
        try await vault.saveClip(pin)
        let plan = try await vault.changeCollections(.duplicate, selected: ["A/Art"])
        XCTAssertEqual(plan.order, ["A","A/Art","A/Art/Ink","A/Art Copy 2","A/Art Copy 2/Ink","A/Art Copy","B"])
        let result = try await vault.loadAllClips()
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.id, pin.id)
        XCTAssertEqual(result.first?.paths, ["A/Art/Ink","B","A/Art Copy 2/Ink"])
        let history = try XCTUnwrap(plan.history)
        let restored = try await vault.replay(history, redo: false)
        XCTAssertEqual(restored.first?.paths, pin.paths)
    }

    @MainActor
    func testCustomGalleryOrderSurvivesReloadAndStaysInItsCollection() async throws {
        let directory = try makeTempDir()
        let keys = MemoryKeyStore()
        let store = try ClipStore(appSupportDirectory: directory, keyStore: keys)
        await store.refreshStateFromVault()
        for title in ["Alpha", "Beta", "Gamma"] {
            let attachment = PinAttachment(data: Data(title.utf8), mimeType: "text/plain", kind: .document, filename: title + ".txt")
            let pin = await store.savePost(rawURL: Clip.clipboardFileURL, folder: "Reference", attachedFile: attachment)
            XCTAssertNotNil(pin)
        }
        store.selectedFolder = "Reference"
        try await store.reloadSearchResults()
        let original = store.clips.map(\.id)
        XCTAssertEqual(original.count, 3)
        let first = try XCTUnwrap(original.first)
        let last = try XCTUnwrap(original.last)
        let expected = Array(original.dropFirst()) + [first]
        let moved = await store.reorderGalleryPin(first, relativeTo: last)
        XCTAssertTrue(moved)
        XCTAssertEqual(store.sortMode, .custom)
        XCTAssertEqual(store.clips.map(\.id), expected)
        let firstOrder = GalleryOrder.moving(first, to: last, in: original)
        XCTAssertEqual(firstOrder, expected)
        XCTAssertNil(GalleryOrder.moving(first, to: UUID(), in: original))

        let records = try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Gallery Order"),
                                                                   includingPropertiesForKeys: nil)
        let encrypted = try Data(contentsOf: XCTUnwrap(records.first))
        XCTAssertNil(encrypted.range(of: Data(first.uuidString.utf8)))
        let reopened = try ClipStore(appSupportDirectory: directory, keyStore: keys)
        await reopened.refreshStateFromVault()
        reopened.selectedFolder = "Reference"
        try await reopened.reloadSearchResults()
        XCTAssertEqual(reopened.clips.map(\.id), expected)
        reopened.selectedFolder = nil
        try await reopened.reloadSearchResults()
        XCTAssertNotEqual(reopened.clips.map(\.id), expected)
        reopened.searchQuery = "Alpha"
        let movedInSearch = await reopened.reorderGalleryPin(first, relativeTo: last)
        XCTAssertFalse(movedInSearch)
    }

    @MainActor
    func testCollectionRemovalOnlyOffersCurrentMembershipsForVisiblePins() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let ink = PinAttachment(data: Data("Ink study fixture".utf8), mimeType: "text/plain", kind: .document, filename: "Ink.txt")
        let artist = PinAttachment(data: Data("Artist fixture".utf8), mimeType: "text/plain", kind: .document, filename: "Artist.txt")
        let first = await store.savePost(rawURL: Clip.clipboardFileURL, folder: "Art/Ink", attachedFile: ink, importedCollections: ["Reference"])
        let second = await store.savePost(rawURL: Clip.clipboardFileURL, folder: "Artist", attachedFile: artist)
        let related = try XCTUnwrap(first)
        let unrelated = try XCTUnwrap(second)
        store.selectedFolder = "Art"
        try await store.reloadSearchResults()
        XCTAssertEqual(store.removableCollectionMemberships(for: [related.id]), ["Art"])
        XCTAssertTrue(store.removableCollectionMemberships(for: [unrelated.id]).isEmpty)
        let removed = await store.batch([related.id]) { _, pin in pin.removeMemberships(["Art"]) }
        XCTAssertTrue(removed)
        let edited = await store.linkedPin(related.id)
        XCTAssertEqual(edited?.paths, ["Reference"])
        XCTAssertNil(edited?.trashedAt)
        XCTAssertTrue(store.removableCollectionMemberships(for: [related.id]).isEmpty)
    }

    func testRemoveMembershipAndRestoreToFolder() {
        var pin = Clip(url: "https://example.org", folder: "Art/Ink")
        pin.additionalFolders = ["Artist", "Design", "Art/Sketch"]
        pin.removeMemberships(["Art"])
        XCTAssertEqual(pin.paths, ["Artist", "Design"])
        pin.removeMemberships(["Design","Artist"])
        XCTAssertTrue(pin.paths.isEmpty)
        pin.isArchived = true
        pin.trashedAt = Date()
        pin.moveToCollection("Recovered")
        XCTAssertEqual(pin.paths, ["Recovered"])
        XCTAssertNil(pin.trashedAt)
        XCTAssertFalse(pin.isArchived)
    }

    func testOfflineMirrorRechecksSameSizeAndDateAfterReplacement() throws {
        let source = try makeTempDir()
        let copy = try makeTempDir()
        let fm = FileManager.default
        for dir in ["clips", "media"] {
            try fm.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try Data([1]).write(to: source.appendingPathComponent("vault-meta.json"))
        let path = "clips/sample.clip.enc"
        let url = source.appendingPathComponent(path)
        let cached = copy.appendingPathComponent(path)
        let date = Date(timeIntervalSince1970: 1700000000)
        func replace(_ target: URL, byte: UInt8) throws {
            try Data([byte]).write(to: target, options: .atomic)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        }
        try replace(url, byte: 1)
        XCTAssertTrue(try EncryptedVault.mirror(from: source, to: copy))
        var verified = Set<OfflineStamp>()
        XCTAssertTrue(try EncryptedVault.mirror(from: source, to: copy, previous: [], verified: &verified))
        XCTAssertFalse(verified.isEmpty)
        try replace(url, byte: 2)
        var next = Set<OfflineStamp>()
        XCTAssertTrue(try EncryptedVault.mirror(from: source, to: copy, previous: verified, verified: &next))
        XCTAssertEqual(try Data(contentsOf: cached), Data([2]))
        try replace(cached, byte: 3)
        XCTAssertTrue(try EncryptedVault.mirror(from: source, to: copy))
        XCTAssertEqual(try Data(contentsOf: cached), Data([2]))
    }

    func testWideGalleryGapsFitNarrowWindows() {
        for mode in GalleryViewMode.allCases {
            let engine = GalleryLayoutEngine(mode: mode, metrics: .init(targetSize: 72, spacing: 96))
            for width: CGFloat in [112, 210, 320, 768] {
                let frames = engine.layout(aspectRatios: Array(repeating: 0.3, count: 20), width: width).frames
                for frame in frames {
                    XCTAssertGreaterThan(frame.width, 0)
                    XCTAssertGreaterThan(frame.height, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, width + 0.01)
                }
            }
        }
    }

    func testGalleryLayoutsFitPhoneAndDesktop() {
        for width: CGFloat in [320, 768, 1440] {
            for mode in GalleryViewMode.allCases {
                let engine = GalleryLayoutEngine(mode: mode, metrics: .init(targetSize: 145))
                let ratios: [CGFloat] = [0, 0.6, 1, 1.8, 4, .infinity, 2, 1, 1]
                let result = engine.layout(aspectRatios: ratios, width: width)
                XCTAssertEqual(result.frames.count, ratios.count)
                for (i, frame) in result.frames.enumerated() {
                    XCTAssertGreaterThan(frame.width, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, width)
                    XCTAssertLessThanOrEqual(frame.maxY, result.contentHeight)
                    for earlier in result.frames.prefix(i) {
                        XCTAssertTrue(frame.intersection(earlier).isEmpty)
                    }
                }
            }
        }
    }

    @MainActor
    func testRenamingCollectionPreservesUnrelatedSearchResults() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        var note = LibraryNote()
        note.title = "Amber"
        note.body = "Reference silhouette"
        store.selectedFolder = "Work/Studies"
        let moved = UUID()
        try await store.saveNote(note, newID: moved)
        store.selectedFolder = "Personal"
        note.title = "Blue"
        let unrelated = UUID()
        try await store.saveNote(note, newID: unrelated)
        store.selectedFolder = nil

        await store.changeCollections(.rename("Sketches"), selected: ["Work"])
        store.searchQuery = "silhouette"
        try await store.reloadSearchResults()
        XCTAssertEqual(Set(store.clips.map(\.id)), [moved, unrelated])
        XCTAssertEqual(store.clips.first { $0.id == moved }?.folder, "Sketches/Studies")
        XCTAssertEqual(store.clips.first { $0.id == unrelated }?.folder, "Personal")
    }

    func testQuickFiltersToggleWithoutDroppingOtherSearchRules() {
        let query = "Lighting type:video is:untagged shape:landscape"
        let image = LibraryFilterPreset.image.toggled(in: query)
        XCTAssertEqual(image, "type:image Lighting is:untagged shape:landscape")
        let square = LibraryFilterPreset.square.toggled(in: image)
        XCTAssertEqual(square, "shape:square type:image Lighting is:untagged")
        let favorite = LibraryFilterPreset.favorite.toggled(in: square)
        XCTAssertTrue(LibraryFilterPreset.favorite.isApplied(to: favorite))
        XCTAssertEqual(LibraryFilterPreset.favorite.toggled(in: favorite), square)
        XCTAssertEqual(LibraryFilterPreset.image.toggled(in: "TYPE:%69mage Ink"), "Ink")
    }

    @MainActor
    func testChangingLibrariesDoesNotCarryOverSearchTextOrHistory() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let original = try XCTUnwrap(store.vaultStatus?.vaultURL)
        store.searchQuery = "Studio lighting"
        await store.recordSearch(store.searchQuery)

        try store.openVault(at: makeTempDir())
        await store.refreshStateFromVault()
        XCTAssertEqual(store.searchQuery, "")
        XCTAssertTrue(store.recentSearches.isEmpty)

        try store.openVault(at: original)
        await store.refreshStateFromVault()
        XCTAssertEqual(store.recentSearches, ["Studio lighting"])
    }

    func testRecentSearchesKeepThreeEncryptedQueriesAcrossReopen() async throws {
        let root = try makeTempDir()
        let record = try makeTempDir().appendingPathComponent("history.enc")
        let keyStore = MemoryKeyStore()
        let vault = try EncryptedVault(vaultURL: root, keyStore: keyStore)
        for query in ["Studio", "Copper", "Ink samples", "Lighting", "  COPPER  "] {
            _ = try await vault.updateSearchHistory(query, at: record)
        }
        let expected = ["COPPER", "Lighting", "Ink samples"]
        let data = try Data(contentsOf: record)
        for term in expected { XCTAssertNil(data.range(of: Data(term.utf8))) }

        let reopened = try EncryptedVault(vaultURL: root, keyStore: keyStore)
        let restored = try await reopened.searchHistory(at: record)
        XCTAssertEqual(restored, expected)
        let cleared = try await reopened.updateSearchHistory(nil, at: record)
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
        let missing = try await reopened.searchHistory(at: record)
        XCTAssertTrue(missing.isEmpty)
    }

    func testDeviceImportPreservesInkPressureAndPropagatesErasures() async throws {
        let source = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        let destination = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        var pencil = InkStroke(pigment: .violet)
        pencil.append(CGPoint(x: -25, y: 40), width: 1.4)
        pencil.append(CGPoint(x: 20, y: 95), width: 5.6)
        try await source.saveInk(InkEdit(added: [pencil], erased: []))
        try await destination.importDeviceLibrary(from: source)
        let copied = try await destination.loadInk()
        XCTAssertEqual(copied, [pencil])

        var independent = InkStroke(pigment: .orange)
        independent.append(.zero, width: 3)
        try await destination.saveInk(InkEdit(added: [independent], erased: []))
        try await source.saveInk(InkEdit(added: [], erased: [pencil.id]))
        try await destination.importDeviceLibrary(from: source)
        try await destination.importDeviceLibrary(from: source)
        let merged = try await destination.loadInk()
        XCTAssertEqual(merged, [independent])
        let journal = try await destination.scanInkEdits()
        XCTAssertEqual(journal.edits.count, 3)
    }

    func testInkMergesOutOfOrderAndFramesAnEmptyCanvas() {
        var line = InkStroke(pigment: .red)
        line.append(CGPoint(x: -400, y: 80), width: 2)
        line.append(CGPoint(x: 400, y: 80), width: 6)
        XCTAssertTrue(line.touches(CGPoint(x: 0, y: 81), radius: 2))
        XCTAssertFalse(line.touches(CGPoint(x: 0, y: 120), radius: 2))
        let added = InkEdit(added: [line], erased: [])
        let removed = InkEdit(added: [], erased: [line.id])
        let restored = line.copyForUndo()
        let undo = InkEdit(added: [restored], erased: [])
        XCTAssertEqual(InkEdit.visible([removed, added, added, undo]), [restored])
        var board = PinBoard()
        board.frame([], in: CGSize(width: 320, height: 600), ink: [line])
        XCTAssertGreaterThan(board.screen(line.samples[0].point).x, 20)
        XCTAssertLessThan(board.screen(line.samples[1].point).x, 300)
        XCTAssertEqual(board.world(board.screen(line.samples[1].point)).x, 400, accuracy: 0.001)
    }

    func testCanvasTouchTransformsRespectViewportAndKeepOtherPinsFixed() throws {
        let id = UUID(), other = UUID()
        var board = PinBoard()
        board.arrangeNew([id, other])
        board.zoom(by: 2, at: CGPoint(x: 47, y: 61))
        let original = try XCTUnwrap(board.placements[id])
        let center = board.screen(original.center)
        let start = CGPoint(x: center.x, y: center.y + 100)
        let moved = board.dragging(id, tool: .move, from: start, to: CGPoint(x: start.x + 48, y: start.y - 24))
        XCTAssertEqual(moved.placements[id]?.center, CGPoint(x: original.center.x + 24, y: original.center.y - 12))
        let resized = board.dragging(id, tool: .resize, from: start, to: CGPoint(x: start.x, y: start.y + 50))
        XCTAssertEqual(resized.placements[id]?.scale, 1.5)
        let rotated = board.dragging(id, tool: .rotate, from: start, to: CGPoint(x: center.x - 100, y: center.y))
        XCTAssertEqual(try XCTUnwrap(rotated.placements[id]).angle, .pi / 2, accuracy: 0.0001)
        for updated in [moved, resized, rotated] {
            XCTAssertEqual(updated.placements[other], board.placements[other])
            XCTAssertEqual(updated.origin, board.origin)
            XCTAssertEqual(updated.zoom, board.zoom)
        }
    }

    func testCanvasZoomSelectionAndLayoutRoundTrip() throws {
        let a = UUID(), b = UUID()
        var board = PinBoard()
        board.arrangeNew([a, b])
        let cursor = CGPoint(x: 140, y: 220)
        let anchor = board.world(cursor)
        board.zoom(by: 2, at: cursor)
        XCTAssertEqual(board.world(cursor), anchor)
        let first = try XCTUnwrap(board.placements[a])
        let second = board.placements[b]
        board.transform([a], around: first.center, translation: CGSize(width: 12, height: -5), scale: 2, angle: .pi / 2)
        let changed = try XCTUnwrap(board.placements[a])
        XCTAssertEqual(changed.center.x, first.center.x + 12)
        XCTAssertEqual(changed.center.y, first.center.y - 5)
        XCTAssertTrue(changed.contains(CGPoint(x: changed.center.x, y: changed.center.y + 190)))
        XCTAssertFalse(changed.contains(CGPoint(x: changed.center.x + 190, y: changed.center.y)))
        XCTAssertEqual(board.placements[b], second)
        board.frame([a, b], in: CGSize(width: 640, height: 480))
        let saved = try JSONEncoder().encode(board)
        var restored = try JSONDecoder().decode(PinBoard.self, from: saved)
        restored.arrangeNew([b, a])
        XCTAssertEqual(restored, board)
    }

    #if os(macOS)
    @MainActor
    func testLiveSessionReturnsOnlyBoundedRenderedPreviews() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 1280, height: 32, bitsPerComponent: 8,
                                             bytesPerRow: 5120, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        canvas.setFillColor(red: 0.8, green: 0.4, blue: 0.1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 1280, height: 32))
        let sourceBytes = NSMutableData()
        let image = try XCTUnwrap(canvas.makeImage())
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(sourceBytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let saved = await store.savePost(rawURL: Clip.clipboardFileURL, attachedImageData: sourceBytes as Data)
        let pin = try XCTUnwrap(saved)
        try store.assistant.start(store)
        defer { store.assistant.stop() }
        let key = try XCTUnwrap(store.assistant.credential)
        let arguments = try JSONEncoder().encode(["id":pin.id.uuidString])
        let data = try await Task.detached {
            try LiveAssistant.call(credential: key, tool: "read_pin_preview", arguments: arguments)
        }.value
        let result = try JSONDecoder().decode([String:String].self, from: data)
        XCTAssertEqual(result["type"], "image")
        XCTAssertEqual(result["mimeType"], "image/jpeg")
        let encoded = try XCTUnwrap(result["data"])
        let bytes = try XCTUnwrap(Data(base64Encoded: encoded))
        XCTAssertNotEqual(bytes, sourceBytes as Data)
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(decoded) as String?, "public.jpeg")
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(decoded, 0, nil)?.width, 768)
        store.assistant.stop()
        do {
            _ = try await Task.detached {
                try LiveAssistant.call(credential: key, tool: "read_pin_preview", arguments: arguments)
            }.value
            XCTFail("Revoked session returned an image.")
        } catch {}
    }

    @MainActor
    func testLiveSessionEditsAndRevocation() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        try store.assistant.start(store)
        defer { store.assistant.stop() }
        let key = try XCTUnwrap(store.assistant.credential)
        func call(_ name: String, _ args: [String:Any], credential: String? = nil) async throws -> [String:Any] {
            let data = try JSONSerialization.data(withJSONObject: args)
            let token = credential ?? key
            let response = try await Task.detached {
                try LiveAssistant.call(credential: token, tool: name, arguments: data)
            }.value
            return try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String:Any])
        }

        let bad = String(key.prefix(37)) + UUID().uuidString
        do { _ = try await call("create_note", ["body":"blocked"], credential: bad); XCTFail() } catch {}
        XCTAssertTrue(store.clips.isEmpty)
        let result = try await call("create_note", ["title":"Sample","body":"Initial body"])
        let id = try XCTUnwrap(result["id"] as? String)
        do { _ = try await call("open_pin", ["id":id]); XCTFail() } catch {}
        store.assistant.reveal = { pin in pin.id.uuidString == id }
        let opened = try await call("open_pin", ["id":id])
        XCTAssertEqual(opened["opened"] as? String, id)
        let edited = try await call("replace_note_text", ["id":id,"find":"Initial","replacement":"Updated"])
        let change = try XCTUnwrap(edited["edit"] as? String)
        XCTAssertEqual(store.clips.first?.postText, "Updated body")
        _ = try await call("undo_edit", ["id":change])
        XCTAssertEqual(store.clips.first?.postText, "Initial body")
        _ = try await call("redo_edit", ["id":change])
        do {
            _ = try await call("update_pins", ["ids":[id,UUID().uuidString],"title":"Partial"])
            XCTFail()
        } catch {}
        XCTAssertEqual(store.clips.first?.title, "Sample")
        _ = try await call("update_pins", ["ids":[id],"tags":["Art","Art"],"collections":["Test/Sub"],"context":"Mood"])
        let read = try await call("read_note", ["id":id])
        XCTAssertEqual(read["body"] as? String, "Updated body")
        XCTAssertEqual(read["tags"] as? [String], ["Art"])
        XCTAssertEqual(read["context"] as? String, "Mood")
        XCTAssertEqual(read["collections"] as? [String], ["Test/Sub"])
        store.assistant.showGallery = { true }
        do { _ = try await call("open_collection", ["folder":"Missing"]); XCTFail() } catch {}
        XCTAssertNil(store.selectedFolder)
        let collection = try await call("open_collection", ["folder":"Test/Sub"])
        XCTAssertEqual(collection["opened"] as? String, "Test/Sub")
        do { _ = try await call("select_pins", ["ids":[id, UUID().uuidString]]); XCTFail() } catch {}
        XCTAssertTrue(store.selection.isEmpty)
        let selected = try await call("select_pins", ["ids":[id]])
        XCTAssertEqual(selected["selected"] as? [String], [id])
        XCTAssertTrue(store.selecting)
        XCTAssertEqual(store.selection.first?.uuidString, id)
        let all = try await call("open_collection", [:])
        XCTAssertTrue(all["opened"] is NSNull)
        XCTAssertFalse(store.selecting)
        let secondNote = try await call("create_note", ["title":"Board mate","body":"Second body"])
        let boardMate = try XCTUnwrap(secondNote["id"] as? String)
        await store.refreshStateFromVault()
        let openedBoard = try await call("read_canvas", [:])
        let originalRows = try XCTUnwrap(openedBoard["placements"] as? [[String:Any]])
        XCTAssertEqual(Set(originalRows.compactMap { $0["id"] as? String }), [id, boardMate])
        do { _ = try await call("arrange_canvas", ["ids":[id, UUID().uuidString],"name":"Column"]); XCTFail() } catch {}
        let arranged = try await call("arrange_canvas", ["ids":[id,boardMate],"name":"Column"])
        XCTAssertEqual(arranged["changed"] as? [String], [id,boardMate])
        await store.refreshStateFromVault()
        let updatedBoard = try await call("read_canvas", [:])
        let movedRows = try XCTUnwrap(updatedBoard["placements"] as? [[String:Any]])
        XCTAssertEqual(Set(movedRows.compactMap { $0["x"] as? Double }).count, 1)
        XCTAssertEqual(Set(movedRows.compactMap { $0["y"] as? Double }).count, 2)
        _ = try await call("create_tag_folder", ["folder":"Work"])
        _ = try await call("move_tag", ["tag":"Art","parent":"Work"])
        XCTAssertEqual(store.tagFolders.groups["Work"], ["art"])
        let directory = try makeTempDir()
        let file = directory.appendingPathComponent("one.txt")
        try Data("Example".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("alias.txt"),
                                                  withDestinationURL: file)
        try store.assistant.allowImports(from: directory)
        let arguments = try JSONEncoder().encode(["files":["one.txt","one.txt","../one.txt","alias.txt"]])
        let imports = try await Task.detached {
            try LiveAssistant.call(credential: key, tool: "import_files", arguments: arguments)
        }.value
        let rows = try JSONDecoder().decode([[String:String]].self, from: imports)
        XCTAssertEqual(rows.compactMap { $0["status"] }, ["saved","duplicate","unavailable","unavailable"])
        XCTAssertEqual(rows.first?["id"], rows.dropFirst().first?["id"])
        try store.assistant.allowImports(from: nil)
        do { _ = try await store.assistant.attachment(named: "one.txt"); XCTFail() } catch {}
        store.assistant.stop()
        do { _ = try await call("read_note", ["id":id]); XCTFail() } catch {}
        try store.assistant.start(store)
        let second = try XCTUnwrap(store.assistant.credential)
        XCTAssertNotEqual(key, second)
        try store.openVault(at: makeTempDir())
        XCTAssertNil(store.assistant.credential)
        XCTAssertNil(store.assistant.expires)
        do { _ = try await call("read_note", ["id":id], credential: second); XCTFail() } catch {}
    }
    #endif

    #if os(macOS)
    @MainActor
    func testGalleryDragExportsAnAttachmentAndKeepsItsCollectionPayload() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let data = Data("Reference from the gallery".utf8)
        let attachment = PinAttachment(data: data, mimeType: "text/plain", filename: "Reference.txt")
        let saved = await store.savePost(rawURL: Clip.clipboardFileURL, attachedFile: attachment)
        let pin = try XCTUnwrap(saved)
        let provider = store.galleryDragProvider(for: pin)
        XCTAssertEqual(provider.suggestedName, "Reference.txt")
        let payload: CollectionDrag = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: CollectionDrag.self) { continuation.resume(with: $0) }
        }
        guard case .pin(let id) = payload else { return XCTFail("Expected the collection drag payload") }
        XCTAssertEqual(id, pin.id)
        let exported = try await readGalleryExport(provider, type: "public.plain-text")
        XCTAssertEqual(exported, data)
    }

    @MainActor
    func testGalleryDragExportsWebLocationsAndCurrentNoteBody() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()

        let link = Clip(url: "https://example.org/a?view=gallery", title: "Reference", notes: "Private notes")
        let linkProvider = store.galleryDragProvider(for: link)
        XCTAssertEqual(linkProvider.suggestedName, "Reference.webloc")
        let locator = try await readGalleryExport(linkProvider, type: "com.apple.web-internet-location")
        let plist = try PropertyListSerialization.propertyList(from: locator, format: nil)
        XCTAssertEqual(plist as? [String: String], ["URL": link.url])

        var note = Clip(url: Clip.clipboardTextURL, title: "Sketches", postText: "First draft", notes: "Private annotation")
        let noteProvider = store.galleryDragProvider(for: note)
        XCTAssertEqual(noteProvider.suggestedName, "Sketches.txt")
        let noteBytes = try await readGalleryExport(noteProvider, type: "public.utf8-plain-text")
        XCTAssertEqual(noteBytes, Data("First draft".utf8))

        note.postText = "Second draft"
        let editedBytes = try await readGalleryExport(store.galleryDragProvider(for: note), type: "public.utf8-plain-text")
        XCTAssertEqual(editedBytes, Data("Second draft".utf8))

        let unsupported = Clip(url: "https://name:secret@example.org/", title: "Do not export")
        let unsupportedProvider = store.galleryDragProvider(for: unsupported)
        XCTAssertFalse(unsupportedProvider.hasItemConformingToTypeIdentifier("com.apple.web-internet-location"))

        try store.openVault(at: makeTempDir())
        do {
            _ = try await readGalleryExport(noteProvider, type: "public.utf8-plain-text")
            XCTFail("A pending drag must not export after switching libraries.")
        } catch {}
    }

    @MainActor
    func testBatchGalleryExportsKeepIndependentFilesAndPinReferences() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let pins = [
            Clip(url: Clip.clipboardTextURL, title: "First", postText: "One"),
            Clip(url: Clip.clipboardTextURL, title: "Second", postText: "Two"),
        ]
        var references = [CollectionDrag]()
        for pin in pins {
            let provider = NSItemProvider()
            let item = store.galleryDragItem(for: pin)
            provider.register(item)
            let reference: CollectionDrag = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadTransferable(type: CollectionDrag.self) { continuation.resume(with: $0) }
            }
            references.append(reference)
            let file = try await readGalleryExport(provider, type: "public.data")
            XCTAssertEqual(file, Data(pin.postText.utf8))
        }
        XCTAssertEqual(CollectionDrag.combinedPinIDs(references), Set(pins.map(\.id)))
        XCTAssertNil(CollectionDrag.combinedPinIDs(references + [.collection("Untrusted mixed drop")]))
    }

    @MainActor
    private func readGalleryExport(_ provider: NSItemProvider, type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                if let error { continuation.resume(throwing: error) }
                else if let url { continuation.resume(with: Result { try Data(contentsOf: url) }) }
                else { continuation.resume(throwing: CocoaError(.fileNoSuchFile)) }
            }
        }
    }
    #endif

    func testCanvasGroupsKeepSpacingAndStayScoped() throws {
        let first = UUID(), second = UUID(), third = UUID(), fourth = UUID(), copy = UUID()
        let visible: Set<UUID> = [first, second, third, fourth]
        let moving: Set<UUID> = [first, second]
        let stationary: Set<UUID> = [third, fourth]
        var root = PinBoard()
        root.arrangeNew([first, second, third, fourth])
        XCTAssertEqual(root.group(moving, among: visible), moving)
        XCTAssertEqual(root.group(stationary, among: visible), stationary)
        XCTAssertEqual(root.expandingGroups([first]), moving)
        XCTAssertTrue(root.group(moving, among: visible).isEmpty)

        let originalFirst = try XCTUnwrap(root.placements[first])
        let fixedFirst = try XCTUnwrap(root.placements[third])
        root.transform(moving, around: .zero, translation: CGSize(width: fixedFirst.center.x - originalFirst.center.x,
                                                                  height: fixedFirst.center.y - originalFirst.center.y))
        let originalGap = root.placements[second]!.center.x - root.placements[first]!.center.x
        root.keepGroupsApart(moving: moving, among: visible)
        let movedBounds = root.placements[first]!.bounds.union(root.placements[second]!.bounds)
        let fixedBounds = root.placements[third]!.bounds.union(root.placements[fourth]!.bounds)
        XCTAssertFalse(movedBounds.intersects(fixedBounds.insetBy(dx: -12, dy: -12)))
        XCTAssertEqual(root.placements[second]!.center.x - root.placements[first]!.center.x, originalGap)
        XCTAssertEqual(root.placements[third], fixedFirst)
        XCTAssertTrue(root.duplicatePlacement(first, as: copy))
        XCTAssertNil(root.placements[copy]?.group)

        var nested = root.projected(into: "References")
        XCTAssertEqual(nested.expandingGroups([first]), [first])
        XCTAssertEqual(nested.group([first, third], among: visible), [first, third])
        root.commit(nested, changed: [first, third], path: "References")
        let decoded = try JSONDecoder().decode(PinBoard.self, from: JSONEncoder().encode(root))
        XCTAssertEqual(decoded.expandingGroups([first]), moving)
        var recovered = decoded.projected(into: "References")
        XCTAssertEqual(recovered.expandingGroups([first]), [first, third])
        XCTAssertEqual(recovered.ungroup([first]), [first, third])
        XCTAssertEqual(recovered.expandingGroups([first]), [first])
    }

    @MainActor
    func testSavedLibraryReconnectsWithoutCreatingAFallback() async throws {
        let directory = try makeTempDir()
        let support = directory.appendingPathComponent("Support")
        let original = directory.appendingPathComponent("Saved")
        let unmounted = directory.appendingPathComponent("Unmounted")
        let manager = FileManager.default
        let keys = MemoryKeyStore()
        let first = try ClipStore(vaultURL: original, appSupportDirectory: support, keyStore: keys)
        await first.refreshStateFromVault()
        let saved = UUID()
        var note = LibraryNote()
        note.title = "Pin already on the drive"
        note.body = "Test the original library."
        try await first.saveNote(note, newID: saved)
        try manager.moveItem(at: original, to: unmounted)

        let reopened = try ClipStore(appSupportDirectory: support, keyStore: keys, waitForSavedLibrary: true)
        XCTAssertTrue(reopened.waitingForSavedLibrary)
        XCTAssertFalse(reopened.isUnlocked)
        XCTAssertFalse(manager.fileExists(atPath: original.path))
        XCTAssertFalse(manager.fileExists(atPath: support.appendingPathComponent("Vault").path))

        try manager.createDirectory(at: original, withIntermediateDirectories: false)
        reopened.retrySavedLibrary()
        XCTAssertTrue(reopened.waitingForSavedLibrary)
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: original.path).isEmpty)
        let manifest = "vault-meta.json"
        try manager.copyItem(at: unmounted.appendingPathComponent(manifest), to: original.appendingPathComponent(manifest))
        reopened.retrySavedLibrary()
        XCTAssertTrue(reopened.waitingForSavedLibrary)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: original.path), [manifest])
        try manager.removeItem(at: original)
        try manager.moveItem(at: unmounted, to: original)

        reopened.retrySavedLibrary()
        await reopened.refreshStateFromVault()
        XCTAssertFalse(reopened.waitingForSavedLibrary)
        XCTAssertTrue(reopened.isUnlocked)
        XCTAssertEqual(reopened.clips.map(\.id), [saved])
    }

    @MainActor
    func testCaptureIntoFolder() async throws {
        let directory = try makeTempDir()
        let store = try ClipStore(appSupportDirectory: directory, keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let first = await store.savePost(rawURL: "First note", folder: "  Ideas ", archiveInBackground: true)
        XCTAssertEqual(first?.folder, "Ideas")
        store.selectedFolder = "Ideas"
        let second = await store.savePost(rawURL: "Second note", folder: "ideas", archiveInBackground: true)
        XCTAssertEqual(second?.folder, "Ideas")
        XCTAssertEqual(store.clips.count, 2)
    }

    func testVaultWithOnlyEncryptedMediaRequiresRecovery() async throws {
        let dir = try makeTempDir()
        let earlier = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        let mediaData = Data("existing media bytes".utf8)
        let media = try await earlier.storeMedia(data: mediaData, originalURL: "https://example.com/image", mimeType: "image/png")
        let key = try await earlier.currentRecoveryKeyBase64()

        let keyStore = MemoryKeyStore()
        let vault = try EncryptedVault(vaultURL: dir, keyStore: keyStore)
        let unlocked = await vault.isUnlocked
        XCTAssertFalse(unlocked)
        XCTAssertNil(try keyStore.loadKey())
        try await vault.unlockWithRecoveryKey(key)
        let loaded = try await vault.loadMediaData(for: media)
        XCTAssertEqual(loaded, mediaData)
    }

    @MainActor
    func testMovePinToFolderPersistsAndFiltersSearch() async throws {
        let directory = try makeTempDir()
        let vaultURL = directory.appendingPathComponent("Vault")
        let keys = MemoryKeyStore()
        let vault = try EncryptedVault(vaultURL: vaultURL, keyStore: keys)
        let pin = Clip(url: "https://example.com/paper", title: "Research paper")
        let other = Clip(url: "https://example.com/notes", title: "Research notes")
        try await vault.saveClip(pin)
        try await vault.saveClip(other)

        let store = try ClipStore(vaultURL: vaultURL, appSupportDirectory: directory, keyStore: keys)
        await store.refreshStateFromVault()
        await store.moveClip(pin, toFolder: "  Reading List  ")
        XCTAssertEqual(store.folders, ["Reading List"])
        let savedPins = try await vault.loadAllClips()
        XCTAssertEqual(savedPins.first { $0.id == pin.id }?.folder, "Reading List")
        XCTAssertNil(savedPins.first { $0.id == other.id }?.folder)

        store.selectedFolder = "Reading List"
        try await store.reloadSearchResults()
        XCTAssertEqual(store.clips.map(\.id), [pin.id])
        store.searchQuery = "Research"
        try await store.reloadSearchResults()
        XCTAssertEqual(store.clips.map(\.id), [pin.id])

        await store.moveClip(pin, toFolder: nil)
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertNil(store.selectedFolder)
        XCTAssertEqual(Set(store.clips.map(\.id)), [pin.id, other.id])
    }

    func testPairedVaultRoundTripWithIndependentKeyStores() async throws {
        let root = try makeTempDir()
        let library = root.appendingPathComponent("Shared")
        let mirror = root.appendingPathComponent("Paired")
        let mac = try EncryptedVault(vaultURL: library, locationKind: .iCloudDrive, keyStore: MemoryKeyStore())
        let keys = MemoryKeyStore()
        let payload = Data("sample attachment".utf8)
        let media = try await mac.storeMedia(data: payload, originalURL: "clipboard://photo", mimeType: "image/png")
        var ids = [UUID]()
        for number in 1...7 {
            let pin = Clip(url: "https://example.org/\(number)", title: "Sample \(number)", media: [media])
            ids.append(pin.id)
            try await mac.saveClip(pin)
        }
        var board = PinBoard()
        board.arrangeNew(ids)
        try await mac.saveBoard(board, changed: Set(ids))
        _ = try await mac.updateSearch("Pictures", query: "type:image")
        var line = InkStroke(pigment: .blue)
        line.append(CGPoint(x: 8, y: 9), width: 2)
        try await mac.saveInk(InkEdit(added: [line], erased: []))
        let phone = try EncryptedVault(vaultURL: library, locationKind: .iCloudDrive, keyStore: keys, openExisting: true)
        let pairing = try await DevicePairing(in: library)
        try pairing.publishRequest(in: mirror)
        let pending = try await DeviceRequest.pending(in: library)
        let paired = try await DeviceRequest.pending(in: mirror)
        let verified = try XCTUnwrap(paired.first)
        XCTAssertEqual(pending.first?.id, verified.id)
        try await verified.approve(mac.currentRecoveryKeyBase64())
        let approval = try await pairing.approvedKey(mirror: mirror, localOnly: true)
        try await phone.unlockWithRecoveryKey(XCTUnwrap(approval))
        await pairing.request.finish()
        let received = try await phone.loadAllClips()
        XCTAssertEqual(Set(received.map(\.id)), Set(ids))
        let data = try await phone.loadMediaData(for: media)
        XCTAssertEqual(data, payload)
        let searches = try await phone.savedSearches()
        XCTAssertEqual(searches["Pictures"], "type:image")
        let ink = try await phone.loadInk()
        XCTAssertEqual(ink.first?.id, line.id)
        let loaded = try await phone.loadBoard()
        var edited = try XCTUnwrap(loaded)
        XCTAssertEqual(edited, board)
        edited.transform([ids[0]], around: .zero, translation: CGSize(width: 10, height: 14))
        try await phone.saveBoard(edited, changed: [ids[0]])
        _ = try await phone.editClip(id: ids[1]) {
            $0.tags = ["Mobile"]
            $0.stackPath = ["Inspiration", "Details"]
        }
        let merged = try await mac.loadBoard()
        XCTAssertEqual(merged, edited)
        let saved = try await mac.loadAllClips()
        XCTAssertEqual(saved.first { $0.id == ids[1] }?.tags, ["Mobile"])
        XCTAssertEqual(saved.first { $0.id == ids[1] }?.stackPath, ["Inspiration", "Details"])
        _ = try await mac.editClip(id: ids[1]) { $0.folder = "Moved" }
        let reopened = try EncryptedVault(vaultURL: library, locationKind: .iCloudDrive, keyStore: keys, openExisting: true)
        let restored = try await reopened.loadAllClips()
        XCTAssertEqual(restored.count, 7)
        let moved = try XCTUnwrap(restored.first { $0.id == ids[1] })
        XCTAssertEqual(moved.folder, "Moved")
        XCTAssertEqual(moved.stackPath, ["Inspiration", "Details"])
    }

    @MainActor
    func testImageEditRoundTripAndUndo() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let bytes = try XCTUnwrap(ColorChip("#113399")).png()
        let saved = await store.savePost(rawURL: Clip.clipboardImageURL, attachedImageData: bytes)
        let pin = try XCTUnwrap(saved)
        let original = try XCTUnwrap(pin.media.first)
        try await store.adjustImage(pinID: pin.id, media: original, framing: ImageFraming(ratio: 2))
        let cropped = try XCTUnwrap(store.clips.first?.media.first)
        let cropBytes = try await store.loadDecryptedMediaBytes(for: cropped)
        XCTAssertEqual(CIImage(data: cropBytes)?.extent.size, CGSize(width: 512, height: 256))
        XCTAssertEqual(store.clips.first?.storedMedia.count, 2)
        try await store.adjustImage(pinID: pin.id, media: cropped, framing: ImageFraming(turns: 1))
        let rotated = try XCTUnwrap(store.clips.first?.media.first)
        let turned = try await store.loadDecryptedMediaBytes(for: rotated)
        XCTAssertEqual(CIImage(data: turned)?.extent.size, CGSize(width: 256, height: 512))
        await store.replayHistory(redo: false)
        XCTAssertEqual(store.clips.first?.media.first?.sha256, cropped.sha256)
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.clips.first?.media.first?.sha256, rotated.sha256)
        await store.refreshStateFromVault()
        try await store.adjustImage(pinID: pin.id, media: rotated, framing: nil)
        XCTAssertEqual(store.clips.first?.media.first?.sha256, original.sha256)
        XCTAssertNil(store.clips.first?.imageOriginals)
        let restored = try await store.loadDecryptedMediaBytes(for: original)
        XCTAssertEqual(restored, bytes)
    }

    @MainActor
    func testRotateSelectionPreservesOriginalsAndGroupsUndo() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        var pins: [Clip] = []
        for color in ["#123456", "#881133"] {
            let square = try XCTUnwrap(ColorChip(color)).png()
            let image = try await ImageFraming(ratio: 2).png(square)
            let saved = await store.savePost(rawURL: Clip.clipboardImageURL, attachedImageData: image)
            pins.append(try XCTUnwrap(saved))
        }
        let before = store.history.undo.count
        try await store.rotateStills(pins + [Clip(url: "https://example.org")], clockwise: true)
        XCTAssertEqual(store.history.undo.count, before + 1)
        XCTAssertEqual(store.history.undo.last?.pins.count, 2)
        for pin in pins {
            let rotated = try XCTUnwrap(store.clips.first { $0.id == pin.id })
            let media = try XCTUnwrap(rotated.media.first)
            XCTAssertEqual(rotated.imageOriginals?[media.id.uuidString], pin.media.first)
            let data = try await store.loadDecryptedMediaBytes(for: media)
            XCTAssertEqual(CIImage(data: data)?.extent.size, CGSize(width: 256, height: 512))
        }
        do {
            try await store.rotateStills(pins, clockwise: false)
            XCTFail("Stale selections must not overwrite newer media")
        } catch PinEdit.Conflict.changed {}
        await store.replayHistory(redo: false)
        for pin in pins { XCTAssertEqual(store.clips.first { $0.id == pin.id }?.media, pin.media) }
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.clips.filter { $0.imageOriginals != nil }.count, 2)
    }

    @MainActor
    func testPaletteCoverageRanksBeforeLimit() throws {
        var accent = Clip(url: "https://example.org/accent")
        var main = Clip(url: "https://example.org/main")
        accent.visual = VisualInfo(text: "", labels: [], colors: ["FF0000"], coverage: [0.03], width: 20, height: 20)
        main.visual = VisualInfo(text: "", labels: [], colors: ["F01010"], coverage: [0.72], width: 20, height: 20)
        let query = LibraryQuery("#ff0000")
        XCTAssertEqual(query.text, "")
        XCTAssertEqual(query.apply([accent, main], folder: nil, filter: .all, sort: .newest, limit: 1).first?.id, main.id)
        XCTAssertEqual(LibraryQuery("car #art").text, "car #art")
        let legacy = try JSONDecoder().decode(VisualInfo.self, from: Data(#"{"text":"","labels":[],"colors":["FF0000"],"width":20,"height":20}"#.utf8))
        XCTAssertNil(legacy.coverage)
        XCTAssertEqual(legacy.colorScore(0xff0000), 1)
    }

    func testCSSColors() {
        XCTAssertEqual(ColorChip("04ffb0")?.cssRGB, "rgb(4, 255, 176)")
        XCTAssertEqual(ColorChip("#ff0080")?.cssHSL, "hsl(330, 100%, 50%)")
        XCTAssertEqual(ColorChip("008000")?.cssHSL, "hsl(120, 100%, 25%)")
        XCTAssertEqual(ColorChip("0000ff")?.cssHSL, "hsl(240, 100%, 50%)")
        XCTAssertEqual(ColorChip("ffffff")?.cssHSL, "hsl(0, 0%, 100%)")
        XCTAssertEqual(ColorChip("000000")?.cssHSL, "hsl(0, 0%, 0%)")
    }

    func testColorChipAndBatchURLs() throws {
        let chip = try XCTUnwrap(ColorChip("#04fFb0"))
        XCTAssertEqual(chip.hex, "04FFB0")
        let png = try chip.png()
        XCTAssertEqual(CIImage(data: png)?.extent.size, CGSize(width: 512, height: 512))
        XCTAssertNil(ColorChip("zzz000"))
        XCTAssertEqual(LinkBatch.links("https://example.org/a\nfile:///private\nhttps://example.org/a https://user:pw@example.org http://example.org/b"), ["https://example.org/a","http://example.org/b"])
    }

    @MainActor
    func testAgentReferencesContainStableIDsAndExcludePrivateFields() throws {
        let pin = Clip(url: "https://example.org/art", title: "Title\nSecond line", tags: ["secret"], notes: "secret")
        let local = Clip(url: Clip.clipboardFileURL, postText: "secret")
        var trash = pin
        trash.trashedAt = Date()
        let value = Clip.agentReferences([pin, local, trash])
        XCTAssertFalse(value.contains("\n"))
        XCTAssertFalse(value.contains("secret"))
        XCTAssertFalse(value.contains("clipboard.local"))
        let records = try JSONDecoder().decode([[String:String]].self, from: Data(value.utf8))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first?["item"], "mypins://item/" + pin.id.uuidString)
        XCTAssertEqual(records.first?["url"], pin.url)
        XCTAssertEqual(records.last?["id"], local.id.uuidString)
    }

    @MainActor
    func testBatchSharingSkipsTrashAndDuplicates() {
        let media = ArchivedMedia(originalURL: "https://example.org/a", encryptedFilename: "a.media.enc",
                                  mimeType: "image/png", byteSize: 1, sha256: "a")
        let pin = Clip(url: media.originalURL, media: [media])
        var trashed = pin
        trashed.trashedAt = Date()
        trashed.media[0].sha256 = "b"
        XCTAssertEqual(ShareOriginals.originals([trashed, pin, pin]), [media])
        let note = Clip(url: Clip.clipboardTextURL, title: "Title", postText: "Body", notes: "Private")
        let link = Clip(url: "https://example.org/", tags: ["private"])
        trashed.media = []
        let items = ShareOriginals.accompanyingItems([note, link, pin, trashed, Clip(url: "https://user:pw@example.org")])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first as? String, "Title\nBody")
        XCTAssertEqual(items.last as? URL, URL(string: link.url))
    }

    @MainActor
    func testStoreTransfersBeyondVisibleResultsAndRetainsConflicts() async throws {
        let sourceURL = try makeTempDir(), destinationURL = try makeTempDir(), support = try makeTempDir()
        let keys = MemoryKeyStore()
        let source = try EncryptedVault(vaultURL: sourceURL, keyStore: keys)
        let targetKeys = LocalVaultKeyStore(directory: support.appendingPathComponent("Vault Keys", isDirectory: true),
                                            vaultURL: destinationURL)
        let target = try EncryptedVault(vaultURL: destinationURL, keyStore: targetKeys)
        let first = Clip(url: "https://example.org/first", folder: "A/One")
        let second = Clip(url: "https://example.org/second", folder: "A/Two")
        try await source.saveClip(first)
        try await source.saveClip(second)
        try await target.saveClip(first)
        let store = try ClipStore(vaultURL: sourceURL, appSupportDirectory: support, keyStore: keys, searchResultLimit: 1)
        await store.refreshStateFromVault()
        let plan = await store.prepareTransfer(["A"])
        let branch = try XCTUnwrap(plan)
        XCTAssertEqual(branch.pins.count, 2)
        var progress = [Int]()
        let result = try await store.transferPins(branch.pins, to: destinationURL, move: true, branch: branch) {
            progress.append($0)
        }
        XCTAssertEqual(progress, [1, 2])
        XCTAssertEqual(result.count, 1)
        XCTAssertTrue(result.retained)
        XCTAssertTrue(store.folders.contains("A/One"))
        let originals = try await source.loadAllClips()
        XCTAssertEqual(originals.filter { $0.trashedAt == nil }.map(\.id), [first.id])
        let saved = try await target.loadAllClips()
        XCTAssertEqual(Set(saved.map(\.id)), [first.id, second.id])
    }

    func testBranchTransferPreservesSharedPinsAndEmptyFolders() async throws {
        let source = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        let target = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        _ = try await source.saveCollectionOrder(["A", "A/Empty", "A/Photos", "AB", "Other"])
        _ = try await target.saveCollectionOrder(["First", "A", "A/Existing"])
        var shared = Clip(url: "https://example.org/shared", folder: "Other")
        shared.additionalFolders = ["A/Photos", "A", "AB"]
        shared.stackPath = ["Summer", "Beach"]
        try await source.saveClip(shared)
        var archived = Clip(url: "https://example.org/archived", folder: "A/Photos")
        archived.isArchived = true
        try await source.saveClip(archived)
        let branch = try await source.prepareBranch(["A", "A/Photos"])
        XCTAssertEqual(branch.paths, ["A", "A/Empty", "A/Photos"])
        XCTAssertEqual(branch.pins.count, 2)
        try await target.receiveBranch(branch)
        for pin in branch.pins {
            _ = try await source.transfer(pin, to: target, move: true, branch: branch)
        }
        let removed = try await source.finishMovingBranch(branch)
        XCTAssertTrue(removed)
        let originals = try await source.loadAllClips()
        let kept = try XCTUnwrap(originals.first { $0.id == shared.id })
        XCTAssertNil(kept.trashedAt)
        XCTAssertEqual(kept.paths, ["Other", "AB"])
        XCTAssertNotNil(originals.first { $0.id == archived.id }?.trashedAt)
        let copies = try await target.loadAllClips()
        let copy = try XCTUnwrap(copies.first { $0.id == shared.id })
        XCTAssertEqual(copy.paths, ["A/Photos", "A"])
        XCTAssertEqual(copy.stackPath, shared.stackPath)
        XCTAssertEqual(copies.first { $0.id == archived.id }?.isArchived, true)
        let order = try await target.collectionOrder()
        XCTAssertEqual(order, ["First", "A", "A/Existing", "A/Empty", "A/Photos"])
        let remaining = try await source.collectionOrder()
        XCTAssertEqual(remaining, ["AB", "Other"])
    }

    func testBranchTransferKeepsConcurrentAdditionsAndTrash() async throws {
        let source = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        _ = try await source.saveCollectionOrder(["A"])
        let empty = try await source.prepareBranch(["A"])
        XCTAssertTrue(empty.pins.isEmpty)
        _ = try await source.saveCollectionOrder(["A/New"])
        let removed = try await source.finishMovingBranch(empty)
        XCTAssertFalse(removed)
        let before = try await source.prepareBranch(["A"])
        var pin = Clip(url: "https://example.org/new", folder: "A/New")
        try await source.saveClip(pin)
        let erased = try await source.finishMovingBranch(before)
        XCTAssertFalse(erased)
        pin.trashedAt = Date()
        try await source.saveClip(pin)
        let after = try await source.prepareBranch(["A"])
        XCTAssertTrue(after.pins.isEmpty)
        let pruned = try await source.finishMovingBranch(after)
        XCTAssertFalse(pruned)
    }

    func testTransferReencryptsAndChecksConflictBeforeTrashing() async throws {
        let source = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        let destination = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        let bytes = Data("sample".utf8)
        let file = try await source.storeMedia(data: bytes, originalURL: "source", mimeType: "text/plain", kind: .document)
        let pin = Clip(url: Clip.clipboardFileURL, media: [file], tags: ["shared"], folder: "A/B")
        try await source.saveClip(pin)
        let moved = try await source.transfer(pin, to: destination, move: true)
        XCTAssertNotNil(moved?.trashedAt)
        let saved = try await destination.loadAllClips()
        XCTAssertEqual(saved.first?.folder,"A/B")
        XCTAssertNil(saved.first?.trashedAt)
        let result = try await destination.loadMediaData(for: file)
        XCTAssertEqual(result, bytes)
        do {
            _ = try await source.transfer(pin, to: destination, move: true)
            XCTFail("Must not overwrite an existing pin")
        } catch NoteIssue.conflict {}
        var newer = pin
        newer.notes = "Edited elsewhere"
        try await source.saveClip(newer)
        let second = try EncryptedVault(vaultURL: makeTempDir(), keyStore: MemoryKeyStore())
        do {
            _ = try await source.transfer(pin, to: second, move: true)
            XCTFail("Must keep a changed source")
        } catch NoteIssue.conflict {}
        let originals = try await source.loadAllClips()
        XCTAssertNil(originals.first?.trashedAt)
        XCTAssertEqual(originals.first?.notes, "Edited elsewhere")
    }

    func testCleanupGroupsExactFilesAndURLsOnly() async throws {
        let file = ArchivedMedia(originalURL: "", encryptedFilename: "one", mimeType: "image/png", byteSize: 120, sha256: "one")
        let a = Clip(url: Clip.clipboardFileURL, media: [file], folder: "First")
        let b = Clip(url: Clip.clipboardImageURL, media: [file], folder: "Second")
        let link = Clip(url: "https://example.org", media: [file])
        var removed = Clip(url: "https://example.org", media: [file])
        removed.trashedAt = Date()
        let pins = [a, b, link, removed, Clip(url: Clip.clipboardTextURL), Clip(url: Clip.clipboardTextURL)]
        let report = LibraryInventory(pins)
        XCTAssertEqual(report.repeats.count, 1)
        XCTAssertEqual(report.repeats.first?.count, 2)
        XCTAssertEqual(report.largest.count, 3)
        XCTAssertEqual(report.diskBytes, 120)
        XCTAssertEqual(report.sharedBytes, 240)
        let index = try SearchIndex(databaseURL: makeTempDir().appendingPathComponent("test.sqlite"))
        try await index.replaceAll(with: [a, removed, link])
        let match = await index.matchingFile("one")
        XCTAssertEqual(match, a.id)
    }

    func testLinkAppearanceAndSnapshotRecovery() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir.appendingPathComponent("Source"), keyStore: MemoryKeyStore())
        let address = "https://www.github.com/example/project"
        let hero = try await vault.storeMedia(data: Data([1, 2]), originalURL: "https://example.org/hero.jpg", mimeType: "image/jpeg")
        let first = try await vault.storeMedia(data: Data([3, 4]), originalURL: address, mimeType: "image/jpeg")
        let second = try await vault.storeMedia(data: Data([5, 6]), originalURL: address, mimeType: "image/jpeg")
        let pin = Clip(url: address, media: [hero])
        try await vault.saveClip(pin)
        XCTAssertEqual(pin.siteName, "GitHub")
        XCTAssertEqual(pin.cardRatio(0.75), 4.0 / 3.0)
        XCTAssertEqual(pin.cardMedia(default: .snapshot), hero)
        XCTAssertNil(pin.cardMedia(default: .title))
        let initial = try await vault.editClip(id: pin.id) { try $0.setSnapshot(first, matching: pin) }
        let captured = try XCTUnwrap(initial)
        XCTAssertEqual(captured.media, [hero])
        XCTAssertEqual(captured.cardMedia(default: .preview), first)
        var test = captured
        test.linkAppearance = .preview
        XCTAssertEqual(test.cardMedia(default: .snapshot), hero)
        test.linkAppearance = .title
        XCTAssertNil(test.cardMedia(default: .preview))
        XCTAssertThrowsError(try test.setSnapshot(second, matching: captured))
        let result = try await vault.recordedEdit(id: pin.id) { try $0.setSnapshot(second, matching: captured) }
        let edit = try XCTUnwrap(result)
        XCTAssertEqual(edit.after.media, [hero])
        XCTAssertEqual(edit.after.savedSnapshot, second)
        let history = LibraryEdit(title: "Capture Website", pins: [edit])
        let restored = try await vault.replay(history, redo: false)
        XCTAssertEqual(restored.first?.savedSnapshot, first)
        let target = try EncryptedVault(vaultURL: dir.appendingPathComponent("Phone"), keyStore: MemoryKeyStore())
        try await target.importDeviceLibrary(from: vault)
        let copy = try await target.loadAllClips()
        XCTAssertEqual(copy.first?.cardMedia(default: .title), first)
        let payload = try await target.loadMediaData(for: first)
        XCTAssertEqual(payload, Data([3,4]))
        XCTAssertEqual(Clip(url: "https://instagram.com/p/item").cardRatio(0.75), 0.75)
        XCTAssertEqual(Clip(url: "https://instagram.com/p/item").cardRatio(2), 1)
        XCTAssertEqual(Clip(url: "https://notgithub.com/item").siteName, "notgithub.com")
        let direct = Clip(url: hero.originalURL, media: [hero])
        XCTAssertNil(direct.siteName)
        XCTAssertEqual(direct.cardRatio(0.5), 0.5)
        XCTAssertEqual(direct.cardMedia(default: .title), hero)
    }

    @MainActor
    func testSnapshotQueueDeduplicatesRetriesAndCancels() async throws {
        let queue = SnapshotQueue()
        let job = SnapshotQueue.Job(Clip(url: "https://example.org"))
        var attempts = 0
        queue.enqueue([job, job]) { _ in
            attempts += 1
            return attempts == 1 ? .retry : .saved
        }
        queue.enqueue([job]) { _ in XCTFail("duplicate queued"); return .skipped }
        for _ in 0..<100 where queue.completed == 0 {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(queue.total, 1)
        XCTAssertEqual(queue.completed, 1)
        XCTAssertEqual(queue.saved, 1)
        queue.enqueue([job], explicit: true) { _ in
            try? await Task.sleep(for: .seconds(5))
            return .saved
        }
        await Task.yield()
        queue.reset()
        await Task.yield()
        XCTAssertEqual(queue.total, 0)
        XCTAssertEqual(queue.saved, 0)
    }

    func testQuickMatchesIncludeOCRAndAuthorsWithoutSurfacingTrash() async throws {
        let index = try SearchIndex(databaseURL: makeTempDir().appendingPathComponent("index.sqlite"))
        var pin = Clip(url: "https://example.org/one", title: "Ceramics", uploaderDisplayName: "Kay Taylor", folder: "Studio")
        pin.visual = VisualInfo(text: "blue porcelain", labels: [], colors: [], width: 480, height: 360)
        pin.context = "Kyoto"
        var trashed = Clip(url: "https://example.org/trash", title: "Taylor")
        trashed.trashedAt = Date()
        let archived = Clip(url: "https://example.org/archived", title: "Taylor", isArchived: true)
        let note = Clip(url: Clip.clipboardTextURL, postText: String(repeating: "Long note ", count: 20000) + "lastword")
        try await index.replaceAll(with: [pin, trashed, archived, note])
        for query in ["Taylor", "porcel", "Kyoto", "ceramics blue"] {
            let matches = try await index.quickMatches(query)
            XCTAssertEqual(matches.map(\.id), [pin.id])
            XCTAssertTrue(matches.first?.detail.contains("Studio") == true)
        }
        let notes = try await index.quickMatches("lastword")
        XCTAssertEqual(notes.first?.id, note.id)
        XCTAssertLessThanOrEqual(notes.first?.title.count ?? 999, 110)
        pin.trashedAt = Date()
        try await index.upsert(pin)
        let removed = try await index.quickMatches("Taylor")
        XCTAssertTrue(removed.isEmpty)
    }

    func testSnapshotBackfillFiltersAndPreservesEdits() async throws {
        let dir = try makeTempDir()
        let index = try SearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite"))
        let vault = try EncryptedVault(vaultURL: dir.appendingPathComponent("Site"), keyStore: MemoryKeyStore())
        let link = Clip(url: "http://example.org/article", title: "example.org")
        let photo = try await vault.storeMedia(data: Data([4]), originalURL: link.url, mimeType: "image/jpeg")
        var current = link
        try current.setSnapshot(photo, matching: link, automatic: true, title: " Example page ")
        XCTAssertEqual(current.title, "Example page")
        XCTAssertNil(current.linkAppearance)
        XCTAssertNil(current.cardMedia(default: .title))
        XCTAssertFalse(WebSnapshot.eligible(current, style: .snapshot))
        XCTAssertThrowsError(try current.setSnapshot(photo, matching: link, automatic: true))
        var renamed = link
        renamed.title = "Mine"
        try renamed.setSnapshot(photo, matching: link, automatic: true, title: "Site title")
        XCTAssertEqual(renamed.title, "Mine")
        var hidden = Clip(url: "https://example.org/private")
        hidden.linkAppearance = .title
        var explicit = Clip(url: "https://example.org/another")
        explicit.linkAppearance = .snapshot
        let ignored = ["localhost", "localhost.local", "127.0.0.1", "[::1]", "192.168.1.2",
                       "example.org:8080", "user:pass@example.org", "example.org/file.mp4"]
            .map { Clip(url: "https://" + $0) }
        try await index.replaceAll(with: [link, hidden, explicit] + ignored)
        let all = await index.missingSnapshots(style: .snapshot)
        XCTAssertEqual(Set(all.map(\.id)), [link.id, explicit.id])
        let only = await index.missingSnapshots(style: .preview)
        XCTAssertEqual(only.map(\.id), [explicit.id])
    }

    @MainActor
    func testWebKitRendersPrivateLinkCardAtFourByThree() async throws {
        _ = NSApplication.shared
        let page = WebSnapshot.makePage()
        XCTAssertFalse(page.configuration.websiteDataStore.isPersistent)
        page.loadHTMLString("""
            <html><head><title>Local Fixture</title></head>
            <body style="margin:0;background:#123456"><div style="width:50%;height:400px;background:#f04020"></div>
            <script>document.title='Unexpected script execution'</script></body></html>
            """, baseURL: nil)
        for _ in 0..<80 {
            if !page.isLoading && page.title != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(300))
        let result = try await WebSnapshot.render(page)
        XCTAssertEqual(result.title, "Local Fixture")
        let image = try XCTUnwrap(NSBitmapImageRep(data: result.bytes))
        XCTAssertEqual(image.pixelsWide * 3, image.pixelsHigh * 4)
        XCTAssertGreaterThanOrEqual(image.pixelsWide, 1100)
    }

    func testSnapshotRejectsBlankPagesAndUpgradesHTTP() throws {
        let url = try XCTUnwrap(URL(string: "http://example.org:80/a%20b?c=2#test"))
        XCTAssertEqual(WebSnapshot.pageURL(url)?.absoluteString, "https://example.org/a%20b?c=2#test")
        let context = try XCTUnwrap(CGContext(data: nil, width: 192, height: 144, bitsPerComponent: 8,
            bytesPerRow: 768, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 192, height: 144))
        XCTAssertFalse(WebSnapshot.hasContent(try XCTUnwrap(context.makeImage())))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 14, y: 35, width: 140, height: 6))
        XCTAssertTrue(WebSnapshot.hasContent(try XCTUnwrap(context.makeImage())))
    }

    func testWebsitePreviewEligibility() {
        var pin = Clip(url: "https://example.org/page")
        XCTAssertEqual(WebSnapshot.link(pin)?.host, "example.org")
        pin.trashedAt = Date()
        XCTAssertNil(WebSnapshot.link(pin))
        for url in [Clip.clipboardTextURL, "file:///tmp/a", "http://user:password@example.org", "javascript:alert(1)"] {
            XCTAssertNil(WebSnapshot.link(Clip(url: url)))
        }
    }

    func testConnectedFolderCopyPreservesOriginals() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("References")
        let eagle = root.appendingPathComponent("Eagle.library")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: eagle, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("original.txt")
        try Data("one".utf8).write(to: file)
        let saved = try ReferenceItem.copy(file, to: folder)
        try Data("two".utf8).write(to: file)
        XCTAssertThrowsError(try ReferenceItem.copy(file, to: folder))
        XCTAssertThrowsError(try ReferenceItem.copy(file, to: eagle))
        XCTAssertEqual(try Data(contentsOf: saved), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("two".utf8))
    }

    func testPinDownloadUsesOriginalBytesAndNeverOverwrites() throws {
        let folder = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = ArchivedMedia(originalURL: "", encryptedFilename: "", mimeType: "image/jpeg",
                                  byteSize: 1, sha256: "a", filename: "../Photo.exe")
        var video = image
        video.kind = .video
        video.mimeType = "video/mp4"
        var audio = image
        audio.kind = .audio
        XCTAssertEqual(PinDownload.originals([image, audio, video]), [video, image])
        let first = try PinDownload.save(Data([1]), media: video, to: folder)
        let next = try PinDownload.save(Data([2]), media: video, to: folder)
        XCTAssertEqual(first, folder.appendingPathComponent("Photo.mp4"))
        XCTAssertEqual(next.lastPathComponent, "Photo 2.mp4")
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
        XCTAssertEqual(try Data(contentsOf: next), Data([2]))
        XCTAssertEqual(try PinDownload.save(Data([3]), media: image, to: folder).lastPathComponent, "Photo.jpg")
    }

    func testBatchRenameConnectedFilesPreflightOrderAndUndo() throws {
        let root = try makeTempDir()
        let files = ReferenceFiles(root: root)
        let a = root.appendingPathComponent("a.JPG")
        let b = root.appendingPathComponent("b.txt")
        let blocker = root.appendingPathComponent("Study 002.JPG")
        try Data("first".utf8).write(to: a)
        try Data("second".utf8).write(to: b)
        let selection = Array(try ReferenceItem.scan(root).reversed())
        XCTAssertEqual(selection.map(\.title), ["b.txt", "a.JPG"])
        try Data("occupied".utf8).write(to: blocker)
        XCTAssertThrowsError(try files.rename(selection, base: "Study"))
        XCTAssertEqual(try Data(contentsOf: b), Data("second".utf8))
        XCTAssertEqual(try Data(contentsOf: blocker), Data("occupied".utf8))
        try FileManager.default.removeItem(at: blocker)
        XCTAssertThrowsError(try files.rename(selection, base: "../elsewhere"))
        let changes = try files.rename(selection, base: "Study")
        XCTAssertEqual(changes.map { $0.to.lastPathComponent }, ["Study 001.txt", "Study 002.JPG"])
        XCTAssertEqual(try Data(contentsOf: changes[1].to), Data("first".utf8))
        try Data("new".utf8).write(to: b)
        XCTAssertThrowsError(try files.undo(changes))
        XCTAssertTrue(FileManager.default.fileExists(atPath: blocker.path))
        try FileManager.default.removeItem(at: b)
        try files.undo(changes)
        XCTAssertEqual(try Data(contentsOf: a), Data("first".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("second".utf8))
    }

    @MainActor
    func testBatchRenamePreviewExportAndHistory() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let bytes = Data("Text file".utf8)
        let attachment = PinAttachment(data: bytes, mimeType: "text/plain", kind: .document, filename: "draft.TXT")
        let saved = await store.savePost(rawURL: Clip.clipboardFileURL, attachedFile: attachment)
        let pin = try XCTUnwrap(saved)
        var pair = pin
        pair.media.append(try XCTUnwrap(pin.media.first))
        XCTAssertEqual(try BatchRename.preview("New", pins: [pin, pair]),
                       ["New 001.TXT", "New 002 - 01.TXT", "New 002 - 02.TXT"])
        XCTAssertThrowsError(try BatchRename.preview(String(repeating: "a", count: 192), pins: [pin, pair]))
        XCTAssertThrowsError(try BatchRename.preview("  ", pins: [pin]))
        let changed = await store.batch([pin.id]) { index, current in
            try BatchRename.apply("Published", to: &current, index: index, count: 1)
        }
        XCTAssertTrue(changed)
        let file = try XCTUnwrap(store.recentClips.first?.media.first)
        XCTAssertEqual(file.encryptedFilename, pin.media.first?.encryptedFilename)
        let export = await store.decryptedMediaTempURL(for: file)
        let path = try XCTUnwrap(export)
        XCTAssertEqual(path.lastPathComponent, "Published.TXT")
        XCTAssertEqual(try Data(contentsOf: path), bytes)
        await store.replayHistory(redo: false)
        XCTAssertEqual(store.recentClips.first?.media.first?.filename, "draft.TXT")
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.recentClips.first?.media.first?.filename, "Published.TXT")
    }

    func testTagPathsAndFileTitles() {
        var file = ArchivedMedia(originalURL: "", encryptedFilename: "hash.media.enc", mimeType: "image/jpeg",
                                 byteSize: 24, sha256: "hash", filename: "test.JPG")
        file.rename("Study 001")
        XCTAssertEqual(file.filename, "Study 001.JPG")
        file.rename("../bad")
        XCTAssertEqual(file.filename, "Study 001.JPG")
        XCTAssertEqual(file.encryptedFilename, "hash.media.enc")
        let pins = [Clip(url: "a", tags: ["Art/Ink"]), Clip(url: "b", tags: ["Artist"])]
        let results = LibraryQuery("tag:art").apply(pins, folder: nil, filter: .all, sort: .newest, limit: 10)
        XCTAssertEqual(results.first?.url, "a")
        XCTAssertEqual(results.count, 1)
    }

    func testGalleryKeyReassignment() {
        let keys = GalleryAction.defaults
        XCTAssertEqual(GalleryAction.allCases.count, keys.count)
        let swapped = GalleryAction.assign("t", at: 0, in: keys)
        XCTAssertTrue(swapped.hasPrefix("tai"))
        let off = GalleryAction.assign("-", at: 0, in: swapped)
        XCTAssertEqual(GalleryAction.bindings(off).first, "-")
        XCTAssertEqual(GalleryAction.bindings("invalid"), Array(keys))
    }

    func testSelectionInfoAndKeyboardGeometry() {
        let a = Clip(url: "a", tags: ["red", "blue"], folder: "One")
        var b = Clip(url: "b", tags: ["red"], folder: "Two")
        b.additionalFolders = ["One"]
        b.visual = VisualInfo(text: "", labels: ["red", "sky"], colors: [], width: 2, height: 2)
        let summary = SelectionSummary([a,b])
        XCTAssertEqual(summary.tags, ["red"])
        XCTAssertEqual(summary.collections, ["One"])
        XCTAssertEqual(summary.suggestions, ["sky"])
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 120), CGRect(x: 110, y: 0, width: 100, height: 80),
                      CGRect(x: 0, y: 130, width: 100, height: 120), CGRect(x: 110, y: 90, width: 100, height: 90)]
        XCTAssertEqual(GalleryNavigation.next(from: 0, frames: frames, horizontal: true, forward: true), 1)
        XCTAssertEqual(GalleryNavigation.next(from: 0, frames: frames, horizontal: false, forward: true), 2)
        XCTAssertEqual(GalleryNavigation.next(from: 3, frames: frames, horizontal: false, forward: false), 1)
        XCTAssertEqual(GalleryNavigation.next(from: 0, frames: frames, horizontal: true, forward: false), 0)
    }

    func testAuthorFiltersMatchFullHandlesWithoutSearchingOtherFields() {
        let original = Clip(url: "https://example.org/one", uploaderHandle: "@maya", uploaderDisplayName: "Maya Green")
        let similar = Clip(url: "https://example.org/two", uploaderHandle: "@mayart", uploaderDisplayName: "Mayart")
        let mentioned = Clip(url: "https://example.org/three", title: "Art by @maya", uploaderHandle: "@other")
        let pins = [original, similar, mentioned]
        let handle = LibraryQuery("author:%40MAYA").apply(pins, folder: nil, filter: .all, sort: .newest, limit: 10)
        XCTAssertEqual(handle.map(\.id), [original.id])
        let name = LibraryQuery("by:Maya%20Green").apply(pins, folder: nil, filter: .all, sort: .newest, limit: 10)
        XCTAssertEqual(name.map(\.id), [original.id])
    }

    func testSmartRulesAndMetadataSort() throws {
        var media = ArchivedMedia(originalURL: "https://example.com/v", encryptedFilename: "x", mimeType: "video/mp4",
                                  kind: .video, byteSize: 2_000_000, sha256: "v")
        media.durationSeconds = 42.25
        media.createdAt = Date(timeIntervalSince1970: 10)
        var pin = Clip(url: media.originalURL, uploaderDisplayName: "Example author", media: [media], folder: "Art Boards")
        pin.stackPath = ["Paint"]
        let other = Clip(url: "https://example.org")
        let location = try XCTUnwrap(SearchRule(field: "location", value: "Art Boards").expression)
        let query = LibraryQuery(location + " by:author longer:40 shorter:43 larger:1 smaller:3 stack:paint")
        XCTAssertEqual(query.apply([other, pin], folder: nil, filter: .all, sort: .smart, limit: 10).map(\.id), [pin.id])
        XCTAssertEqual(LibraryQuery("").apply([other, pin], folder: nil, filter: .all, sort: .duration, limit: 1).first?.id, pin.id)
        XCTAssertEqual(LibraryQuery("").apply([pin, other], folder: nil, filter: .all, sort: .created, limit: 1).first?.id, other.id)
        XCTAssertNil(SearchRule(field: "width", value: "-3").expression)
        XCTAssertNil(SearchRule(field: "longer", value: "NaN").expression)
        XCTAssertNil(SearchRule(field: "color", value: "red").expression)
    }

    func testNoteWorkspaceOnlyExchangesEligibleDrafts() throws {
        let file = try makeTempDir().appendingPathComponent("notes.json")
        let note = Clip(url: Clip.clipboardTextURL, postText: "First")
        var trashed = Clip(url: Clip.clipboardTextURL, postText: "Deleted")
        trashed.trashedAt = Date()
        var document = NoteWorkspace([note, trashed, Clip(url: "https://example.com")])
        XCTAssertEqual(document.entries.count, 1)
        XCTAssertFalse(document.entries[0].draft.hasChanges)
        XCTAssertThrowsError(try document.write(id: UUID(), title: "Unknown", body: "Content"))
        _ = try document.write(id: note.id, title: "Title", body: "Changed")
        let created = try document.write(id: nil, title: "New", body: "Hello")
        try document.save(file)
        let loaded = try NoteWorkspace.load(file)
        XCTAssertEqual(loaded.entries.count, 2)
        XCTAssertTrue(loaded.entries.allSatisfy { $0.draft.hasChanges })
        XCTAssertEqual(loaded.entries.last?.id, created)
        var changed = note
        try loaded.entries[0].draft.apply(to: &changed)
        XCTAssertEqual(changed.postText, "Changed")
        XCTAssertThrowsError(try loaded.entries[0].draft.apply(to: &changed))
        try Data("[]".utf8).write(to: file)
        XCTAssertThrowsError(try NoteWorkspace.load(file))
    }

    func testStandaloneNoteGuardsAndSearch() throws {
        var clip = Clip(url: Clip.clipboardTextURL, title: "First", postText: "original")
        var draft = LibraryNote(clip)
        draft.body = "Look at https://example.com/image"
        try draft.apply(to: &clip)
        XCTAssertEqual(clip.rawExtractedText, draft.body)
        XCTAssertThrowsError(try draft.apply(to: &clip))
        var conflicting = LibraryNote(clip)
        conflicting.title = "Other title"
        clip.trashedAt = Date()
        XCTAssertThrowsError(try conflicting.apply(to: &clip))
        clip.trashedAt = nil
        let link = Clip(url: "https://example.com")
        let results = LibraryQuery("type:note").apply([clip, link], folder: nil, filter: .all, sort: .smart, limit: 20)
        XCTAssertEqual(results.map(\.id), [clip.id])
        XCTAssertThrowsError(try LibraryNote().validate())
    }

    func testAppearanceStaysWithEachLibrary() throws {
        let root = try makeTempDir()
        let a = root.appendingPathComponent("One"), b = root.appendingPathComponent("Two")
        let suite = UUID().uuidString
        let legacy = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            for name in [suite, LibraryAppearance.name(for: a), LibraryAppearance.name(for: b)] {
                legacy.removePersistentDomain(forName: name)
            }
        }
        legacy.set(125.0, forKey: "gallerySize")
        let first = LibraryAppearance.open(a, legacy: legacy, sort: .smart)
        first.set(180.0, forKey: "gallerySize")
        first.set(2, forKey: "libraryTheme")
        first.set(false, forKey: "readFinderTags")
        first.set(false, forKey: "keepCollectionView")
        let second = LibraryAppearance.open(b, legacy: legacy, sort: .mostMedia)
        XCTAssertEqual(second.double(forKey: "gallerySize"), 125)
        let restored = LibraryAppearance.open(a, legacy: legacy, sort: .mostMedia)
        XCTAssertEqual(restored.double(forKey: "gallerySize"), 180)
        XCTAssertEqual(restored.object(forKey: "keepCollectionView") as? Bool, false)
        XCTAssertNil(second.object(forKey: "keepCollectionView"))
        XCTAssertEqual(restored.integer(forKey: "libraryTheme"), 2)
        XCTAssertNil(second.object(forKey: "libraryTheme"))
        XCTAssertEqual(restored.object(forKey: "readFinderTags") as? Bool, false)
        XCTAssertNil(second.object(forKey: "readFinderTags"))
        XCTAssertEqual(restored.string(forKey: "browseSort"), SortMode.smart.rawValue)
        XCTAssertEqual(second.string(forKey: "browseSort"), SortMode.mostMedia.rawValue)
    }

    func testMediaReaderAndVideoCoverMetadata() throws {
        var file = ArchivedMedia(originalURL: "https://example.org/file", encryptedFilename: "file.media.enc",
                                 mimeType: "application/pdf; version=1.7", kind: .document, byteSize: 1, sha256: "a")
        XCTAssertTrue(file.isPDF)
        file.mimeType = "application/octet-stream"
        file.filename = "Samples.PDF"
        XCTAssertTrue(file.isPDF)
        file.filename = "sample.mp4"
        file.kind = .video
        XCTAssertFalse(file.isPDF)
        XCTAssertEqual(file.thumbnailID, "a")
        file.coverSeconds = 1.25
        let decoded = try JSONDecoder().decode(ArchivedMedia.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded.previewTime, 1.25)
        XCTAssertNotEqual(decoded.thumbnailID, "a")
        file.coverSeconds = .infinity
        XCTAssertEqual(file.previewTime, 0)
    }

    func testFolderSearchUsesOnlyLocalImagesInsideRootAndCachesResults() async throws {
        let root = try makeTempDir()
        let other = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }
        let urls = [root.appendingPathComponent("001.png"), root.appendingPathComponent("note.txt"),
                    other.appendingPathComponent("002.png"), root.appendingPathComponent("alias.png")]
        for url in urls.prefix(3) { try Data([0]).write(to: url) }
        try FileManager.default.createSymbolicLink(at: urls[3], withDestinationURL: urls[2])
        let items = urls.map { ReferenceItem(id: $0, title: $0.lastPathComponent, folders: [], tags: []) }
        let index = ReferenceSearch { url in
            (try? Data(contentsOf: url)) == Data([0]) ? "sunflower" : "changed"
        }
        let terms = try await index.terms(for: items, root: root, progress: { _,_,_ in }, query: "sunflower")
        XCTAssertEqual(terms, [urls[0]: "sunflower"])
        try Data([1]).write(to: urls[0])
        let again = try await index.terms(for: items, root: root, progress: { _,_,_ in }, query: "flower")
        XCTAssertEqual(again, terms)
        XCTAssertTrue(try ReferenceItem.matches(items, query: "flower", byMeaning: false, imageTerms: terms).isEmpty)
        XCTAssertEqual(try ReferenceItem.matches(items, query: "flower", byMeaning: true, imageTerms: terms).first?.id, urls[0])
        let many = Array(repeating: items[0], count: 15)
        XCTAssertEqual(try ReferenceItem.matches(many, query: "flower", byMeaning: true, imageTerms: terms, limit: 10).count, 15)
        XCTAssertLessThanOrEqual(try ReferenceItem.matches(many, query: "garden", byMeaning: true, imageTerms: terms, limit: 10).count, 10)
    }

    func testVisionDescriptionFromPixels() async throws {
        let png = try XCTUnwrap(ColorChip("#113399")).png()
        let info = try await VisualInfo.analyze(png)
        let signature = try XCTUnwrap(info.imageSignature)
        XCTAssertEqual(signature.count, 768)
        XCTAssertEqual(ImageSignature.similarity(signature, signature), 1)
        let decoded = try JSONDecoder().decode(VisualInfo.self, from: JSONEncoder().encode(info))
        XCTAssertEqual(decoded, info)
    }

    func testVisualMatchBeatsPaletteAndRejectsInvalidData() throws {
        var seed = Clip(url: "a"), lookalike = Clip(url: "b"), samePalette = Clip(url: "c")
        let vector = [Float](repeating: 0.25, count: 768)
        let descriptor = try XCTUnwrap(ImageSignature.encode(vector))
        seed.visual = VisualInfo(text: "", labels: ["fabric"], colors: ["FF0000"], imageSignature: descriptor, width: 20, height: 10)
        lookalike.visual = VisualInfo(text: "", labels: [], colors: ["0000FF"], imageSignature: descriptor, width: 10, height: 20)
        samePalette.visual = seed.visual
        samePalette.visual?.imageSignature = ImageSignature.encode(vector.map { -$0 })
        XCTAssertEqual(VisualRank.ordered([samePalette, lookalike, seed], around: seed.id).map(\.url), ["a","b","c"])
        let names = ["c","b","a"]
        let cached = Dictionary(uniqueKeysWithValues: [samePalette, lookalike, seed].map { ($0.url, $0.visual!.imageSignature!) })
        let old = [samePalette, lookalike, seed].map { pin in
            var copy = pin
            copy.media = [ArchivedMedia(originalURL: "", encryptedFilename: "", mimeType: "image/png", byteSize: 1, sha256: copy.url)]
            copy.visual?.imageSignature = nil
            return copy
        }
        XCTAssertEqual(VisualRank.ordered(old, around: seed.id, local: cached).map(\.url), names.reversed().map { $0 })
        XCTAssertTrue(old.allSatisfy { $0.visual?.imageSignature == nil })
        XCTAssertNil(ImageSignature.similarity(Data([1]), descriptor))
        XCTAssertNil(ImageSignature.similarity(Data(count: 768), descriptor))
        XCTAssertNil(ImageSignature.encode([Float](repeating: .nan, count: 768)))
    }

    func testSettingSearchMatchesAllWordsAcrossTitleAndAliases() {
        XCTAssertTrue(SettingSearch("   ").isEmpty)
        XCTAssertTrue(SettingSearch("zoom FIT").matches("Zoom on Open", "fit fill"))
        XCTAssertFalse(SettingSearch("zoom RAW").matches("Zoom on Open", "fit fill"))
    }

    func testResidentSearchAndReopenedDatabaseAgree() async throws {
        let path = try makeTempDir().appendingPathComponent("search.sqlite")
        let index = try SearchIndex(databaseURL: path)
        var pins = (0..<9).map { Clip(url: "https://example.org/\($0)", title: "Tile \($0)") }
        for i in pins.indices {
            if i % 3 == 0 { pins[i].folder = "Root/Child" }
            if i % 2 == 0 { pins[i].trashedAt = Date() }
        }
        try await index.replaceAll(with: pins)
        pins[1].title = "Updated"
        try await index.upsert(pins[1])
        try await index.delete(id: pins[3].id)
        let disk = try SearchIndex(databaseURL: path)
        for filter: ClipFilter in [.all, .trash, .inbox] {
            for query in ["", "Tile", "Updated", "is:untagged"] {
                for limit in [0, 1, 2, -1] {
                    let cached = try await index.search(query: query, filter: filter, limit: limit, sort: .newest)
                    let original = try await disk.search(query: query, filter: filter, limit: limit, sort: .newest)
                    XCTAssertEqual(cached.map(\.id), original.map(\.id))
                }
            }
        }
        let child = try await index.search(query: "", folder: "Root")
        XCTAssertTrue(child.isEmpty)
    }

    func testVisualRankingUsesLabelsAndPaletteAndKeepsTiesStable() {
        var red = Clip(url: "red"), blue = Clip(url: "blue"), close = Clip(url: "close")
        red.visual = VisualInfo(text: "", labels: ["fabric"], colors: ["FF0000"], width: 10, height: 10)
        blue.visual = VisualInfo(text: "", labels: ["ocean"], colors: ["0000FF"], width: 10, height: 10)
        close.visual = VisualInfo(text: "", labels: ["fabric"], colors: ["EE1111"], width: 9, height: 10)
        let input = [Clip(url: "a"), blue, Clip(url: "b"), red, close]
        XCTAssertEqual(VisualRank.ordered(input, around: red.id).map(\.url), ["red", "close", "blue", "a", "b"])
        XCTAssertEqual(VisualRank.ordered(input, around: UUID()), input)
    }

    func testStackNavigationAndEncryptedRecordCompatibility() throws {
        var a = Clip(url: "https://example.org/a")
        var b = Clip(url: "https://example.org/b")
        let legacy = try JSONEncoder().encode(a)
        XCTAssertNil(try JSONDecoder().decode(Clip.self, from: legacy).stackPath)
        a.stackPath = StackGroup.change(["Ink"], under: [], to: "Art")
        b.stackPath = ["Art", "Paper"]
        XCTAssertEqual(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(a)).stackPath, ["Art", "Ink"])
        let result = StackGroup.scope([a, b], path: ["Art", "Missing"])
        XCTAssertEqual(result.path, ["Art"])
        XCTAssertEqual(result.groups.map(\.id), ["Ink", "Paper"])
        XCTAssertEqual(StackGroup.scope([a, b], path: ["Art", "Ink"]).pins.map(\.id), [a.id])
        XCTAssertEqual(StackGroup.change(a.stackPath, under: [], to: nil), ["Ink"])
        XCTAssertEqual(StackGroup.change(a.stackPath, under: ["Art"], to: "Ink"), a.stackPath)
        XCTAssertEqual(StackGroup.change(a.stackPath, under: ["Other"], to: nil), a.stackPath)
    }

    func testArrangeCanvasPreservesOtherPinsAndTransforms() throws {
        let ids = (0..<6).map { _ in UUID() }
        var board = PinBoard()
        board.arrangeNew(ids)
        board.placements[ids[0]]?.scale = 2
        board.placements[ids[0]]?.angle = 0.35
        let original = board
        for layout in PinBoard.Arrangement.allCases {
            board.arrange(Array(ids.prefix(5)) + [ids[0], UUID()], as: layout)
            XCTAssertEqual(board.placements.count, 6)
            XCTAssertEqual(board.placements[ids[5]], original.placements[ids[5]])
            XCTAssertEqual(board.placements[ids[0]]?.scale, 2)
            XCTAssertEqual(board.placements[ids[0]]?.angle, 0.35)
            let a = try XCTUnwrap(board.placements[ids[0]])
            let b = try XCTUnwrap(board.placements[ids[1]])
            XCTAssertEqual(a.bounds.intersects(b.bounds), layout == .stack)
            XCTAssertEqual(board.origin, original.origin)
        }
    }

    func testConnectedNoteRefusesConcurrentChanges() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("Note.md")
        try Data("original".utf8).write(to: url)
        var note = try ConnectedNote(url)
        note.text = "edit"
        try note.save()
        XCTAssertEqual(try ConnectedNote(url).text, "edit")
        try Data("external change".utf8).write(to: url)
        XCTAssertThrowsError(try note.save())
        XCTAssertEqual(try ConnectedNote(url).text, "external change")
    }

    func testIncrementalIndexMatchesFreshScan() async throws {
        let directory = try makeTempDir()
        let current = try SearchIndex(databaseURL: directory.appendingPathComponent("current.sqlite"))
        let fresh = try SearchIndex(databaseURL: directory.appendingPathComponent("fresh.sqlite"))
        var items = (0..<250).map { Clip(url: "https://example.org/\($0)", title: "Example \($0)") }
        try await current.replaceAll(with: items)
        try await current.replaceAll(with: items.reversed())
        items.removeFirst(80)
        items[0].title = "Revised"
        items[1].folder = "Other"
        items.append(Clip(url: "https://example.org/red", title: "Red Car"))
        try await current.replaceAll(with: items)
        try await fresh.replaceAll(with: items)
        try await fresh.replaceAll(with: items, rebuild: true)
        for query in ["", "Example", "Revised", "Car"] {
            let a = try await current.search(query: query, limit: -1, sort: .nameAscending)
            let b = try await fresh.search(query: query, limit: -1, sort: .nameAscending)
            XCTAssertEqual(a.map(\.id), b.map(\.id))
        }
        let results = try await current.search(query: "similar:Red Car")
        XCTAssertEqual(results.first?.id, items.last?.id)
        try await current.replaceAll(with: [])
        let gone = try await current.search(query: "similar:Red Car")
        XCTAssertTrue(gone.isEmpty)
    }

    func testRotateAndCropCreateIndependentCopy() async throws {
        let input = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 40))
        let data = try XCTUnwrap(CIContext().pngRepresentation(of: input, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()))
        var framing = ImageFraming()
        framing.turns = -1
        let rotated = try await framing.render(data, preview: false)
        XCTAssertEqual(rotated.width, 40)
        XCTAssertEqual(rotated.height, 80)
        framing.ratio = 1
        framing.zoom = 2
        let result = try await framing.png(data)
        XCTAssertEqual(CIImage(data: result)?.extent.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(CIImage(data: data)?.extent.size, CGSize(width: 80, height: 40))
    }

    @MainActor
    func testBatchEditSearchAndTrashAcrossReload() async throws {
        let directory = try makeTempDir()
        let url = directory.appendingPathComponent("Vault")
        let keys = MemoryKeyStore()
        let vault = try EncryptedVault(vaultURL: url, keyStore: keys)
        let first = Clip(url: "https://example.org/a")
        let second = Clip(url: "https://example.org/b")
        try await vault.saveClip(first)
        try await vault.saveClip(second)
        let store = try ClipStore(vaultURL: url, appSupportDirectory: directory, keyStore: keys)
        await store.refreshStateFromVault()
        let changed = await store.batch([second.id,first.id]) { i, pin in
            pin.title = "Image \(i + 1)"
            pin.tags = ["Red Car"]
            pin.folder = "Original"
            pin.additionalFolders = ["Other/Work"]
            pin.visual = VisualInfo(text: "flamingo", labels: ["vehicle"], colors: ["FE1020"], width: 200, height: 100)
        }
        XCTAssertTrue(changed)
        XCTAssertTrue(store.folders.contains("Other"))
        let query = "flamingo tag:red%20car color:#ff0000 shape:landscape site:example.org"
        await store.saveSearch("Cars", query: query)
        let fresh = try ClipStore(vaultURL: url, appSupportDirectory: directory, keyStore: keys)
        await fresh.refreshStateFromVault()
        XCTAssertEqual(fresh.searches["Cars"], query)
        fresh.selectedFolder = "Other"
        fresh.searchQuery = query
        try await fresh.reloadSearchResults()
        XCTAssertEqual(fresh.clips.count, 2)
        fresh.searchQuery = ""
        fresh.preferences.sortMode = .nameAscending
        try await fresh.reloadSearchResults()
        XCTAssertEqual(fresh.clips.map(\.id), [second.id,first.id])
        await fresh.editClip(id: first.id) { $0.trashedAt = Date() }
        XCTAssertEqual(fresh.clips.map(\.id), [second.id])
        fresh.selectedFilter = .trash
        try await fresh.reloadSearchResults()
        XCTAssertEqual(fresh.clips.map(\.id), [first.id])
        await fresh.editClip(id: first.id) { $0.trashedAt = nil }
        XCTAssertTrue(fresh.clips.isEmpty)
        fresh.selectedFilter = .all
        try await fresh.reloadSearchResults()
        XCTAssertEqual(fresh.clips.count, 2)
    }

    func testLegacyFullTextRowIDsSurviveUpdateRemovalAndReopen() async throws {
        let url = try makeTempDir().appendingPathComponent("migrate.sqlite")
        var a = Clip(url: "https://example.com/one", title: "Cobalt")
        let b = Clip(url: "https://example.com/two", title: "Crimson")
        do {
            let index = try SearchIndex(databaseURL: url)
            try await index.replaceAll(with: [a,b])
        }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "UPDATE clips_fts SET rowid=rowid+900;", nil,nil,nil), SQLITE_OK)
        sqlite3_close(db)
        let reopened = try SearchIndex(databaseURL: url)
        a.title = "Lilac"
        try await reopened.upsert(a)
        try await reopened.delete(id: b.id)
        let one = try await reopened.search(query: "Lilac")
        let old = try await reopened.search(query: "Cobalt")
        let removed = try await reopened.search(query: "Crimson")
        XCTAssertEqual(one.map(\.id), [a.id])
        XCTAssertTrue(old.isEmpty && removed.isEmpty)
        try await reopened.upsert(b)
        let restored = try await reopened.search(query: "Crimson")
        XCTAssertEqual(restored.map(\.id), [b.id])
    }

    func testVaultActivityDetectsAtomicWritesAndHasFallback() async throws {
        let root = try makeTempDir()
        for dir in ["clips","media"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        let now = ContinuousClock.now
        let watch = VaultActivity(root: root, now: now)
        XCTAssertFalse(watch.needsRefresh(now: now))
        XCTAssertTrue(watch.needsRefresh(now: now.advanced(by: .seconds(31))))
        try Data([1]).write(to: root.appendingPathComponent("clips/a"), options: .atomic)
        for _ in 0..<100 where !watch.needsRefresh(now: now) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(watch.needsRefresh(now: now))
        XCTAssertTrue(VaultActivity(root: root.appendingPathComponent("missing")).needsRefresh())
    }

    func testSearchIndexFTS5HandlesAtUsernamesAndDeadLinks() async throws {
        let dir = try makeTempDir()
        let index = try SearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite"))

        let clip1 = Clip(
            url: "https://x.com/asciimoo/status/999",
            title: "Nogon local search engine",
            postText: "Released a new version of nogon with full text search",
            rawExtractedText: "Offline archived paragraph about self-hosted knowledge bases",
            uploaderHandle: "@asciimoo",
            platform: "x.com",
            tags: ["search", "agpl"]
        )
        let clip2 = Clip(
            url: "https://basicappleguy.com/basicappleblog/basicclips",
            title: "BasicClips",
            postText: "Bookmarking app for Mac",
            uploaderHandle: "@basicappleguy",
            platform: "basicappleguy.com",
            isFavorite: true
        )

        try await index.upsert(clip1)
        try await index.upsert(clip2)

        let byHandle = try await index.search(query: "@asciimoo")
        XCTAssertEqual(byHandle.map(\.id), [clip1.id])

        let byBody = try await index.search(query: "knowledge")
        XCTAssertEqual(byBody.map(\.id), [clip1.id])

        let favorites = try await index.search(query: "", filter: .favorites)
        XCTAssertEqual(favorites.map(\.id), [clip2.id])
    }

    func testHTMLMetadataParserExtractsOpenGraphImagesAndHandle() {
        let html = """
        <!doctype html>
        <html>
        <head>
          <title>Cool Setup (@alex_dev)</title>
          <meta property="og:title" content="Cool Desk Setup &amp; Notes" />
          <meta property="og:description" content="Minimalist desk setup photo" />
          <meta property="og:image" content="/images/desk-hero.jpg" />
          <meta name="twitter:creator" content="@alex_dev" />
        </head>
        <body>
          <article>
            <p>Here is the full post body preserved offline.</p>
            <img src="https://cdn.example.com/photo2.png" />
            <img src="/favicon.ico" />
          </article>
        </body>
        </html>
        """
        let baseURL = URL(string: "https://example.com/posts/42")!
        let parsed = HTMLMetadataParser.parse(html: html, baseURL: baseURL)

        XCTAssertEqual(parsed.title, "Cool Desk Setup & Notes")
        XCTAssertEqual(parsed.uploaderHandle, "@alex_dev")
        XCTAssertEqual(parsed.imageURLs, [
            "https://example.com/images/desk-hero.jpg",
            "https://cdn.example.com/photo2.png"
        ])
        XCTAssertTrue(parsed.bodyText.contains("full post body preserved offline"))
    }

    func testPostExtractorDownloadsAndEncryptsImages() async throws {
        let dir = try makeTempDir()
        let vault = try EncryptedVault(vaultURL: dir, locationKind: .customFolder, keyStore: MemoryKeyStore())

        let mockHTTP = MockHTTPClient()
        let postURL = URL(string: "https://mastodon.social/@gargron/112233")!
        let apiURL = URL(string: "https://mastodon.social/api/v1/statuses/112233")!
        let imgURL = URL(string: "https://files.mastodon.social/media/photo.png")!

        let statusJSON = """
        {
          "url": "https://mastodon.social/@gargron/112233",
          "content": "<p>Archiving posts offline with myPins!</p>",
          "account": { "acct": "gargron", "display_name": "Eugen" },
          "media_attachments": [
            { "type": "image", "url": "https://files.mastodon.social/media/photo.png", "description": "Screenshot" }
          ]
        }
        """
        mockHTTP.responses[apiURL.absoluteString] = HTTPResponseData(
            data: Data(statusJSON.utf8),
            statusCode: 200,
            mimeType: "application/json",
            finalURL: apiURL
        )
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
        mockHTTP.responses[imgURL.absoluteString] = HTTPResponseData(
            data: fakePNG,
            statusCode: 200,
            mimeType: "image/png",
            finalURL: imgURL
        )

        let extractor = PostExtractor(http: mockHTTP)
        let draft = try await extractor.extractPost(from: postURL.absoluteString)
        XCTAssertEqual(draft.uploaderHandle, "@gargron@mastodon.social")
        XCTAssertEqual(draft.mediaCandidates.count, 1)

        let savedMedia = await extractor.downloadAndEncryptMedia(candidates: draft.mediaCandidates, into: vault)
        XCTAssertEqual(savedMedia.count, 1)
        XCTAssertEqual(savedMedia.first?.altText, "Screenshot")

        let decrypted = try await vault.loadMediaData(for: savedMedia[0])
        XCTAssertEqual(decrypted, fakePNG)
    }

    func testPostExtractorParsesBlueskyAndYouTubeAndXHandles() async throws {
        let mockHTTP = MockHTTPClient()

        // Bluesky post
        let bskyAPI = "https://public.api.bsky.app/xrpc/app.bsky.feed.getPostThread?uri=at://alice.bsky.social/app.bsky.feed.post/3k123&depth=0"
        let bskyJSON = """
        {
          "thread": {
            "post": {
              "author": { "handle": "alice.bsky.social", "displayName": "Alice" },
              "record": { "text": "Look at this cool macOS tool!" },
              "embed": {
                "images": [{ "fullsize": "https://cdn.bsky.app/img/feed_fullsize/1.jpg", "alt": "App preview" }]
              }
            }
          }
        }
        """
        mockHTTP.responses[bskyAPI] = HTTPResponseData(
            data: Data(bskyJSON.utf8),
            statusCode: 200,
            mimeType: "application/json",
            finalURL: URL(string: bskyAPI)!
        )

        // YouTube oEmbed
        var ytComps = URLComponents(string: "https://www.youtube.com/oembed")!
        ytComps.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            URLQueryItem(name: "format", value: "json")
        ]
        let ytAPIURL = ytComps.url!
        let ytJSON = """
        {
          "title": "SwiftUI Menu Bar Apps",
          "author_name": "Code Channel",
          "author_url": "https://www.youtube.com/@codechannel",
          "thumbnail_url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        }
        """
        mockHTTP.responses[ytAPIURL.absoluteString] = HTTPResponseData(
            data: Data(ytJSON.utf8),
            statusCode: 200,
            mimeType: "application/json",
            finalURL: ytAPIURL
        )

        let extractor = PostExtractor(http: mockHTTP)
        let bskyDraft = try await extractor.extractPost(from: "https://bsky.app/profile/alice.bsky.social/post/3k123")
        XCTAssertEqual(bskyDraft.uploaderHandle, "@alice.bsky.social")
        XCTAssertEqual(bskyDraft.postText, "Look at this cool macOS tool!")
        XCTAssertEqual(bskyDraft.mediaCandidates.first?.url, "https://cdn.bsky.app/img/feed_fullsize/1.jpg")

        let ytDraft = try await extractor.extractPost(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(ytDraft.uploaderHandle, "@codechannel")
        XCTAssertEqual(ytDraft.title, "SwiftUI Menu Bar Apps")
        XCTAssertTrue(ytDraft.mediaCandidates.contains { $0.url.contains("maxresdefault.jpg") })

        // Offline fallback when X fails to respond still captures @username from URL
        let xDraft = try await extractor.extractPost(from: "https://x.com/basicappleguy/status/777888")
        XCTAssertEqual(xDraft.uploaderHandle, "@basicappleguy")
        XCTAssertEqual(xDraft.archiveStatus, .offlineLinkOnly)
    }

    @MainActor
    func testClipStoreEndToEndSaveSearchAndDelete() async throws {
        let dir = try makeTempDir()
        let vaultDir = dir.appendingPathComponent("vault", isDirectory: true)
        let indexURL = dir.appendingPathComponent("index.sqlite")

        let store = try ClipStore(
            vaultURL: vaultDir,
            indexDatabaseURL: indexURL,
            keyStore: MemoryKeyStore(),
            httpClient: MockHTTPClient()
        )
        await store.refreshStateFromVault()

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let saved = await store.savePost(
            rawURL: "https://x.com/someone_cool/status/555",
            tags: ["inspiration", "ui"],
            notes: "Great layout",
            attachedImageData: png
        )
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.uploaderHandle, "@someone_cool")
        XCTAssertEqual(saved?.media.count, 1)

        store.searchQuery = "@someone_cool"
        try await store.reloadSearchResults()
        XCTAssertEqual(store.clips.count, 1)

        if let saved {
            let loadedBytes = try await store.loadDecryptedMediaBytes(for: saved.media[0])
            XCTAssertEqual(loadedBytes, png)

            await store.deleteClip(saved)
            XCTAssertTrue(store.clips.isEmpty)
        }
    }

    @MainActor
    func testVideoAndGIFExtractionPreviewAndSave() async throws {
        let dir = try makeTempDir()
        let vaultDir = dir.appendingPathComponent("vault", isDirectory: true)
        let indexURL = dir.appendingPathComponent("index.sqlite")

        let mockHTTP = MockHTTPClient()
        let tweetAPI = "https://api.fxtwitter.com/2/status/4242"
        let mp4URL = "https://video.twimg.com/ext_tw_video/4242/pu/vid/sample.mp4"
        let gifURL = "https://cdn.example.com/loop.gif"

        let fxJSON = """
        {
          "status": {
            "url": "https://x.com/motion_artist/status/4242",
            "text": "Looping animation test",
            "author": { "screen_name": "motion_artist", "name": "Motion Artist" },
            "media": {
              "photos": [{ "url": "\(gifURL)" }],
              "videos": [{
                "url": "https://video.twimg.com/manifest.m3u8",
                "thumbnail_url": "\(gifURL)",
                "formats": [{ "container": "mp4", "bitrate": 512000, "url": "\(mp4URL)" }]
              }]
            }
          }
        }
        """
        mockHTTP.responses[tweetAPI] = HTTPResponseData(
            data: Data(fxJSON.utf8),
            statusCode: 200,
            mimeType: "application/json",
            finalURL: URL(string: tweetAPI)!
        )
        // Minimal valid ISO BMFF `ftypisom` header for MP4 detection
        let fakeMP4 = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D, 0x00, 0x00, 0x02, 0x00])
        mockHTTP.responses[mp4URL] = HTTPResponseData(
            data: fakeMP4,
            statusCode: 200,
            mimeType: "video/mp4",
            finalURL: URL(string: mp4URL)!
        )

        let store = try ClipStore(
            vaultURL: vaultDir,
            indexDatabaseURL: indexURL,
            keyStore: MemoryKeyStore(),
            httpClient: mockHTTP
        )
        await store.refreshStateFromVault()

        let inputURL = "https://twitter.com/motion_artist/status/4242"
        store.loadPreview(for: inputURL)
        // Wait briefly for preview task
        for _ in 0..<30 where store.activePreview == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.activePreview?.draft.uploaderHandle, "@motion_artist")
        XCTAssertEqual(store.activePreview?.media.first?.kind, .video)
        XCTAssertEqual(store.activePreview?.media.first?.mimeType, "video/mp4")

        // The preview canonicalized the URL to x.com. Saving the original input should
        // still reuse the preview after the mocked network responses are removed.
        mockHTTP.responses.removeValue(forKey: tweetAPI)
        mockHTTP.responses.removeValue(forKey: mp4URL)
        let saved = await store.savePost(rawURL: inputURL)
        XCTAssertEqual(saved?.url, "https://x.com/motion_artist/status/4242")
        XCTAssertEqual(saved?.usedStructuredExtraction, true)
        XCTAssertEqual(saved?.media.first?.kind, .video)
        XCTAssertEqual(saved?.media.first?.mimeType, "video/mp4")

        if let videoMedia = saved?.media.first {
            let tempURL = await store.decryptedMediaTempURL(for: videoMedia)
            XCTAssertNotNil(tempURL)
            XCTAssertEqual(tempURL?.pathExtension, "mp4")
        }
        store.cleanupTempMediaFiles()

        // Verify GIF HTML extraction & detection
        let gifHTML = """
        <html><head>
          <meta property="og:title" content="Animated GIF Post" />
          <meta property="og:image" content="\(gifURL)" />
        </head><body></body></html>
        """
        let htmlPostURL = URL(string: "https://example.com/gif-post")!
        mockHTTP.responses[htmlPostURL.absoluteString] = HTTPResponseData(
            data: Data(gifHTML.utf8),
            statusCode: 200,
            mimeType: "text/html",
            finalURL: htmlPostURL
        )
        let fakeGIF = Data("GIF89a\u{01}\u{00}\u{01}\u{00}\u{00}\u{00}\u{00};".utf8)
        mockHTTP.responses[gifURL] = HTTPResponseData(
            data: fakeGIF,
            statusCode: 200,
            mimeType: "image/gif",
            finalURL: URL(string: gifURL)!
        )
        let gifSaved = await store.savePost(rawURL: htmlPostURL.absoluteString)
        XCTAssertEqual(gifSaved?.media.first?.mimeType, "image/gif")
        XCTAssertEqual(gifSaved?.media.first?.kind, .image)
        XCTAssertEqual(gifSaved?.usedStructuredExtraction, false)
    }

    func testPictureScaleAndBounds() {
        let view = CGSize(width: 300, height: 300)
        let image = CGSize(width: 1200, height: 600)
        XCTAssertEqual(PictureMode.fit.size(pixels: image, in: view, scale: 2, zoom: 1), CGSize(width: 300, height: 150))
        let fill = PictureMode.fill.size(pixels: image, in: view, scale: 2, zoom: 1)
        XCTAssertEqual(fill, CGSize(width: 600, height: 300))
        XCTAssertEqual(PictureMode.original.size(pixels: image, in: view, scale: 3, zoom: 1), CGSize(width: 400, height: 200))
        XCTAssertEqual(PictureMode.auto.size(pixels: view, in: view, scale: 2, zoom: 1), CGSize(width: 150, height: 150))
        XCTAssertEqual(PictureMode.bounded(CGSize(width: -200, height: 40), image: fill, viewport: view), CGSize(width: -150, height: 0))
    }

    func testLinkListsAndServiceNames() throws {
        let input = "https://a.test/one\nhttps://b.test/2?a=1&b=2  https://a.test/one"
        XCTAssertEqual(ImportArguments.linkList(input), ["https://a.test/one", "https://b.test/2?a=1&b=2"])
        XCTAssertNil(ImportArguments.linkList("https://a.test/one note https://b.test/"))
        XCTAssertNil(ImportArguments.linkList("https://a.test/one https://user:pass@b.test"))
        let parent = UUID()
        XCTAssertEqual(ImportArguments.queuedID(parent, offset: 0), parent)
        let ids = (0...600).map { ImportArguments.queuedID(parent, offset: $0) }
        XCTAssertEqual(ids[256], ImportArguments.queuedID(parent, offset: 256))
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(CaptureService.match(URL(string: "https://mobile.twitter.com/item")!), .x)
        XCTAssertEqual(CaptureService.match(URL(string: "https://youtu.be/video")!), .youtube)
        XCTAssertEqual(CaptureService.match(URL(string: "https://pin.it/post")!), .pinterest)
        XCTAssertNil(CaptureService.match(URL(string: "https://notinstagram.com/test")!))
    }

    @MainActor
    func testMergeExactFilesRejectsStaleReviewAndSupportsUndo() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let data = try XCTUnwrap(ColorChip("#112233")).png()
        for path in ["A", "B"] {
            _ = await store.savePost(rawURL: Clip.clipboardImageURL, tags: [path], notes: path, folder: path, attachedImageData: data)
        }
        let stale = store.clips
        XCTAssertEqual(stale.count, 2)
        let changed = try XCTUnwrap(stale.first)
        await store.editClip(id: changed.id) { $0.notes = "Edited elsewhere"; $0.isFavorite = true }
        do {
            try await store.consolidateFiles(stale)
            XCTFail("A change during review must stop cleanup")
        } catch PinEdit.Conflict.changed {}
        await store.refreshStateFromVault()
        let reviewed = store.clips
        let plan = try LibraryInventory.consolidation(reviewed)
        XCTAssertThrowsError(try LibraryInventory.consolidation([changed,changed]))
        try await store.consolidateFiles(reviewed)
        XCTAssertEqual(store.clips.count, 1)
        let keeper = try XCTUnwrap(store.clips.first)
        XCTAssertEqual(keeper.id, plan.pins.first?.before.id)
        XCTAssertEqual(Set(keeper.paths), ["A","B"])
        XCTAssertEqual(Set(keeper.tags), ["A","B"])
        XCTAssertTrue(keeper.isFavorite)
        await store.replayHistory(redo: false)
        XCTAssertEqual(store.clips.count, 2)
        XCTAssertEqual(store.clips.first { $0.id == changed.id }?.notes, "Edited elsewhere")
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.clips.count, 1)
        XCTAssertEqual(store.clips.first?.id, keeper.id)
    }

    @MainActor
    func testDuplicateDecisionsStayInsideBatchAndLibrary() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let url = "https://example.com/a"
        let first = await store.savePost(rawURL: url, folder: "A", captureChoice: .link)
        let pin = try XCTUnwrap(first)
        store.appearance.set(true, forKey: "ask.reuseWebLinks")
        store.appearance.set(true, forKey: "ask.reuseLocalFiles")
        var calls = 0
        let batch = DuplicateSession(multiple: true) { _, multiple in
            XCTAssertTrue(multiple)
            calls += 1
            return (.skipAll, true)
        }
        for _ in 0..<2 {
            let kept = await store.savePost(rawURL: url, folder: "B", captureChoice: .link, duplicates: batch)
            XCTAssertEqual(kept?.id, pin.id)
            XCTAssertEqual(kept?.paths, ["A"])
        }
        XCTAssertEqual(batch.skipped, 2)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(store.appearance.bool(forKey: "ask.reuseWebLinks"))
        let later = DuplicateSession { _, _ in (.later, false) }
        let pending = await store.savePost(rawURL: url, folder: "B", captureChoice: .link, duplicates: later)
        XCTAssertNil(pending)
        XCTAssertFalse(store.isBusy)
        XCTAssertEqual(store.clips.count, 1)
        let reuse = DuplicateSession { _, _ in (.reuse, true) }
        let filed = await store.savePost(rawURL: url, folder: "B", captureChoice: .link, duplicates: reuse)
        XCTAssertEqual(filed?.id, pin.id)
        XCTAssertEqual(Set(filed?.paths ?? []), ["A","B"])
        XCTAssertTrue(store.appearance.bool(forKey: "reuseWebLinks"))
        XCTAssertFalse(store.appearance.bool(forKey: "ask.reuseWebLinks"))
        XCTAssertTrue(store.appearance.bool(forKey: "ask.reuseLocalFiles"))
        let data = try XCTUnwrap(ColorChip("#aa1111")).png()
        let file = await store.savePost(rawURL: Clip.clipboardImageURL, attachedImageData: data)
        let separate = DuplicateSession { _, _ in (.separate, true) }
        let copy = await store.savePost(rawURL: Clip.clipboardImageURL, attachedImageData: data, duplicates: separate)
        XCTAssertNotNil(copy)
        XCTAssertNotEqual(file?.id, copy?.id)
        XCTAssertFalse(store.appearance.bool(forKey: "ask.reuseLocalFiles"))
        let note = await store.savePost(rawURL: url, notes: "New", captureChoice: .link, duplicates: batch)
        XCTAssertNotEqual(note?.id, pin.id)
        XCTAssertEqual(note?.notes, "New")
        XCTAssertEqual(batch.skipped, 2)
    }

    @MainActor
    func testCaptureRulesAndUndoLinkReuse() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let url = "https://www.instagram.com/p/first/"
        store.appearance.set(CaptureMode.link.rawValue, forKey: CaptureService.instagram.key)
        store.appearance.set(true, forKey: "reuseWebLinks")
        XCTAssertEqual(store.captureMode(for: url), .link)
        store.loadPreview(for: url)
        XCTAssertFalse(store.isPreviewLoading)
        let first = await store.savePost(rawURL: url, tags: ["red"], notes: "original", folder: "A", archiveInBackground: true)
        let pin = try XCTUnwrap(first)
        XCTAssertEqual(pin.archiveStatus, .offlineLinkOnly)
        XCTAssertTrue(pin.media.isEmpty)
        let second = await store.savePost(rawURL: url, tags: ["blue"], folder: "B")
        XCTAssertEqual(second?.id, pin.id)
        XCTAssertEqual(second?.notes, "original")
        XCTAssertEqual(second?.tags, ["red", "blue"])
        XCTAssertEqual(Set(second?.paths ?? []), ["A", "B"])
        await store.replayHistory(redo: false)
        XCTAssertEqual(store.clips.first?.tags, ["red"])
        XCTAssertEqual(store.clips.first?.paths, ["A"])
        let separate = await store.savePost(rawURL: url, notes: "new")
        XCTAssertNotEqual(separate?.id, pin.id)
    }

    @MainActor
    func testSampleCollectionRetryAndUndo() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let data = try XCTUnwrap(ColorChip("#122244")).png()
        do {
            _ = try await store.addSamples(.light) { work in
                if work.id == 437853 { throw URLError(.timedOut) }
                return data
            }
            XCTFail("Expected a failed download")
        } catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }
        XCTAssertTrue(store.clips.isEmpty)
        let added = try await store.addSamples(.light) { _ in data }
        XCTAssertEqual(added, 3)
        XCTAssertEqual(Set(store.clips.map(\.url)), Set(SampleGallery.light.works.map(\.source)))
        let repeated = try await store.addSamples(.light) { _ in throw URLError(.badURL) }
        XCTAssertEqual(repeated, 0)
        await store.replayHistory(redo: false)
        XCTAssertTrue(store.clips.isEmpty)
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.clips.count, 3)
    }

    @MainActor
    func testMediaAndCompanionCardUndoTogether() async throws {
        let page = URL(string: "https://example.com/work")!
        let image = URL(string: "https://example.com/art.png")!
        let mock = MockHTTPClient()
        mock.responses[page.absoluteString] = HTTPResponseData(
            data: Data("<meta property=\"og:image\" content=\"\(image.absoluteString)\">".utf8),
            statusCode: 200, mimeType: "text/html", finalURL: page)
        mock.responses[image.absoluteString] = HTTPResponseData(data: try XCTUnwrap(ColorChip("#122244")).png(),
                                                               statusCode: 200, mimeType: "image/png", finalURL: image)
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: mock)
        await store.refreshStateFromVault()
        let saved = await store.savePost(rawURL: page.absoluteString, archiveInBackground: true, captureChoice: .both)
        XCTAssertEqual(saved?.media.count, 1)
        XCTAssertEqual(store.clips.count, 2)
        XCTAssertEqual(store.clips.filter { $0.linkAppearance == .title }.count, 1)
        await store.replayHistory(redo: false)
        XCTAssertTrue(store.clips.isEmpty)
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.clips.count, 2)
    }

    @MainActor
    func testUndoClearedSearchAndRedo() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        var note = LibraryNote()
        note.title = "Porcelain"
        note.body = "blue porcelain"
        try await store.saveNote(note)
        note.title = "Ceramic"
        note.body = "red ceramic"
        try await store.saveNote(note)
        store.searchQuery = "porcelain"
        try await store.reloadSearchResults()
        XCTAssertEqual(store.clips.count, 1)
        store.clearSearch()
        XCTAssertEqual(store.searchQuery, "")
        await store.replayHistory(redo: false)
        XCTAssertEqual(store.searchQuery, "porcelain")
        XCTAssertEqual(store.clips.count, 1)
        await store.replayHistory(redo: true)
        XCTAssertEqual(store.searchQuery, "")
        XCTAssertEqual(store.clips.count, 2)
    }

    @MainActor
    func testShowInCollectionRevealsPinFromSearchIncludingStack() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore())
        await store.refreshStateFromVault()
        let id = UUID()
        var note = LibraryNote()
        note.title = "Vase"
        note.body = "red ceramic"
        try await store.saveNote(note, newID: id, source: URL(string: "https://example.org/vase"),
                                 destination: "References/Ceramic")
        await store.editClip(id: id) { $0.stackPath = ["Vases"] }
        let updated = try XCTUnwrap(store.clips.first(where: { $0.id == id }))
        store.searchQuery = "ceramic"
        try await store.reloadSearchResults()
        await store.showInCollection(updated)
        XCTAssertEqual(store.selectedFolder, "References/Ceramic")
        XCTAssertEqual(store.stackPath, ["Vases"])
        XCTAssertEqual(store.searchQuery, "")
        XCTAssertEqual(store.collectionReveal, id)
        store.didRevealInCollection(id)
        XCTAssertNil(store.collectionReveal)
    }

    func testInstagramRetryDelay() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(CaptureRetry.deadline("180", now: now), now.addingTimeInterval(180))
        XCTAssertEqual(CaptureRetry.deadline("Thu, 01 Jan 1970 00:10:00 GMT", now: now), now.addingTimeInterval(600))
        XCTAssertEqual(CaptureRetry.deadline("0", now: now), now.addingTimeInterval(60))
        XCTAssertEqual(CaptureRetry.deadline(nil, now: now), now.addingTimeInterval(900))
        XCTAssertNil(CaptureRetry.deadline("1000000", now: now))
    }

    @MainActor
    func testInstagramRetryReusesSavedLinkAndPreservesEdits() async throws {
        let page = URL(string: "https://www.instagram.com/p/unit123/")!
        let image = URL(string: "https://example.org/asset.png")!
        let mock = MockHTTPClient()
        mock.responses[page.absoluteString] = .init(data: Data(), statusCode: 429, mimeType: nil, finalURL: page, retryAfter: "900")
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: mock)
        await store.refreshStateFromVault()
        let value = await store.savePost(rawURL: page.absoluteString, captureChoice: .media)
        let pin = try XCTUnwrap(value)
        let job = try XCTUnwrap(CaptureRetry.load(store.appearance).first)
        XCTAssertEqual(job.id, pin.id)
        await store.editClip(id: pin.id) { clip in
            clip.title = "My own title"
            clip.notes = "keep this"
            clip.tags = ["keep"]
        }
        mock.responses[page.absoluteString] = .init(data: Data("""
        <meta property="og:title" content="Remote title">
        <meta property="og:image" content="\(image.absoluteString)">
        """.utf8), statusCode: 200, mimeType: "text/html", finalURL: page)
        mock.responses[image.absoluteString] = .init(data: try XCTUnwrap(ColorChip("#117766")).png(), statusCode: 200,
                                                     mimeType: "image/png", finalURL: image)
        await store.retryDueCapture(now: job.date.addingTimeInterval(-1))
        XCTAssertEqual(store.clips.first?.media.count, 0)
        await store.retryDueCapture(now: job.date.addingTimeInterval(1))
        let updated = try XCTUnwrap(store.clips.first)
        XCTAssertEqual(store.clips.count, 1)
        XCTAssertEqual(updated.id, pin.id)
        XCTAssertEqual(updated.media.count, 1)
        XCTAssertEqual(updated.title, "My own title")
        XCTAssertEqual(updated.notes, "keep this")
        XCTAssertEqual(updated.tags, ["keep"])
        XCTAssertTrue(CaptureRetry.load(store.appearance).isEmpty)
    }

    @MainActor
    func testInstagramRetriesStopForDeletedAndLinkOnlyPins() async throws {
        let page = URL(string: "https://www.instagram.com/reel/unit234/")!
        let mock = MockHTTPClient()
        mock.responses[page.absoluteString] = .init(data: Data(), statusCode: 429, mimeType: nil, finalURL: page)
        let store = try ClipStore(appSupportDirectory: makeTempDir(), keyStore: MemoryKeyStore(), httpClient: mock)
        await store.refreshStateFromVault()
        _ = await store.savePost(rawURL: page.absoluteString, captureChoice: .link)
        XCTAssertTrue(CaptureRetry.load(store.appearance).isEmpty)
        let value = await store.savePost(rawURL: page.absoluteString, notes: "new", captureChoice: .media)
        let pin = try XCTUnwrap(value)
        let job = try XCTUnwrap(CaptureRetry.load(store.appearance).first)
        await store.editClip(id: pin.id) { $0.trashedAt = Date() }
        await store.retryDueCapture(now: job.date.addingTimeInterval(1))
        XCTAssertTrue(CaptureRetry.load(store.appearance).isEmpty)
    }

    @MainActor
    func testCaptureCommitsLinkWithPreviewBeforeArchivingMedia() async throws {
        let directory = try makeTempDir()
        let page = URL(string: "https://example.com/featured")!
        let image = URL(string: "https://example.com/featured.gif")!
        let mock = MockHTTPClient()
        mock.responses[page.absoluteString] = HTTPResponseData(
            data: Data("""
                <meta property="og:title" content="Featured Pin">
                <meta property="og:image" content="\(image.absoluteString)">
                """.utf8),
            statusCode: 200, mimeType: "text/html", finalURL: page
        )
        mock.responses[image.absoluteString] = HTTPResponseData(
            data: Data("GIF89a\u{01}\u{00}\u{01}\u{00}\u{00}\u{00}\u{00};".utf8),
            statusCode: 200, mimeType: "image/gif", finalURL: image
        )
        let store = try ClipStore(appSupportDirectory: directory, httpClient: mock)
        await store.refreshStateFromVault()
        store.loadPreview(for: page.absoluteString)
        for _ in 0..<100 where store.activePreview == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.activePreview?.media.count, 1)

        // Saving a prepared preview must persist the link even if the site stops responding.
        mock.responses.removeAll()
        var feedback = [Int]()
        let saved = await store.savePost(rawURL: page.absoluteString, archiveInBackground: true,
                                         archiveFinished: { feedback.append($0?.media.count ?? -1) })
        let pin = try XCTUnwrap(saved)
        XCTAssertEqual(pin.title, "Featured Pin")
        XCTAssertTrue(pin.media.isEmpty)
        XCTAssertNil(store.activePreview)
        XCTAssertEqual(store.recentClips.first?.id, pin.id)

        store.searchQuery = "does not match"
        try await store.reloadSearchResults()
        XCTAssertTrue(store.clips.isEmpty)
        for _ in 0..<100 where feedback.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(feedback, [1])
        XCTAssertEqual(store.recentClips.first?.media.count, 1)
        let archive = try await store.basicClipsArchive()
        XCTAssertEqual(archive?.clips.count, 1)
        XCTAssertEqual(archive?.clips.first?.id, pin.id)
        XCTAssertEqual(archive?.clips.first?.media.first?.mimeType, "image/gif")
    }

    @MainActor
    func testBrowserNoteKeepsPageAndDestination() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let page = try XCTUnwrap(URL(string: "https://example.org/source"))
        var draft = LibraryNote()
        draft.body = "Selected excerpt"
        let id = UUID()
        try await store.saveNote(draft, newID: id, source: page, destination: "Reading")
        let note = await store.linkedPin(id)
        XCTAssertEqual(note?.sourceLinks, [page.absoluteString])
        XCTAssertEqual(note?.folder, "Reading")
        XCTAssertEqual(note?.postText, draft.body)
    }

    @MainActor
    func testCaptureSavesCopiedPlainTextAsASearchableNote() async throws {
        let store = try ClipStore(appSupportDirectory: makeTempDir(), httpClient: MockHTTPClient())
        await store.refreshStateFromVault()
        let input = "Ideas for the next release.\nA second line."
        let saved = await store.savePost(rawURL: input, archiveInBackground: true)
        XCTAssertEqual(saved?.url, Clip.clipboardTextURL)
        XCTAssertEqual(saved?.postText, input)
        store.searchQuery = "second line"
        try await store.reloadSearchResults()
        XCTAssertEqual(store.clips.first?.id, saved?.id)
    }

    func testMediaPriorityAndBinaryDetection() async throws {
        let pageURL = URL(string: "https://example.com/post")!
        let html = """
        <video src=/play?id></video>
        <video><source src="/clip.mov" type="video/quicktime"></video>
        <picture><source src="/still.webp" type="image/webp"></picture>
        """
        let parsed = HTMLMetadataParser.parse(html: html, baseURL: pageURL)
        XCTAssertEqual(parsed.videoURLs, ["https://example.com/play?id", "https://example.com/clip.mov"])

        let client = MockHTTPClient()
        let fixtures: [(path: String, data: Data, mime: String)] = [
            ("still.webp", Data("RIFF0000WEBP".utf8), "image/webp"),
            ("loop.gif", Data("GIF89a".utf8), "image/gif"),
            ("clip.mov", Data([0, 0, 0, 12]) + Data("ftypqt  ".utf8), "video/quicktime"),
            ("another", Data([0x1A, 0x45, 0xDF, 0xA3, 0x42, 0x82, 0x84]) + Data("webm".utf8), "video/webm")
        ]
        let candidates = fixtures.enumerated().map { index, fixture in
            let url = pageURL.deletingLastPathComponent().appendingPathComponent(fixture.path)
            client.responses[url.absoluteString] = HTTPResponseData(
                data: fixture.data, statusCode: 200, mimeType: "application/octet-stream", finalURL: url
            )
            return ExtractedPostDraft.MediaCandidate(url: url.absoluteString, kind: index >= 2 ? .video : .image)
        }
        let extractor = PostExtractor(http: client)
        let limited = await extractor.downloadPreviewMedia(candidates: candidates, options: .init(maxImagesPerPost: 1))
        XCTAssertEqual(limited.map(\.mimeType), ["video/quicktime"])
        let full = await extractor.downloadPreviewMedia(candidates: candidates)
        XCTAssertEqual(full.map(\.mimeType), [fixtures[2].mime, fixtures[3].mime, fixtures[1].mime, fixtures[0].mime])
    }

    func testSmartSortSurfacesVideoClipsFirst() async throws {
        let dir = try makeTempDir()
        let idx = try SearchIndex(databaseURL: dir.appendingPathComponent("idx.sqlite"))

        // Clip A: no media (plain link)
        let clipA = Clip(url: "https://example.com/a", title: "Plain Link", savedAt: Date(timeIntervalSinceNow: -100))
        // Clip B: has an image
        let imgMedia = ArchivedMedia(
            originalURL: "https://example.com/img.png",
            encryptedFilename: "img.enc",
            mimeType: "image/png",
            byteSize: 1024,
            sha256: "aabbcc"
        )
        let clipB = Clip(url: "https://example.com/b", title: "Image Post",
                         savedAt: Date(timeIntervalSinceNow: -50), media: [imgMedia, imgMedia])
        // Clip C: a single video outranks two still images in Smart.
        let vidMedia = ArchivedMedia(
            originalURL: "https://example.com/vid.mp4",
            encryptedFilename: "vid.enc",
            mimeType: "video/mp4",
            kind: .video,
            byteSize: 2048,
            sha256: "ddeeff"
        )
        let clipC = Clip(url: "https://example.com/c", title: "Video Post",
                         savedAt: Date(timeIntervalSinceNow: -200), media: [vidMedia])

        try await idx.upsert(clipA)
        try await idx.upsert(clipB)
        try await idx.upsert(clipC)

        // Smart sort: video clip should come first even though it was saved earlier
        let smartResults = try await idx.search(query: "", filter: .all, sort: .smart)
        XCTAssertFalse(smartResults.isEmpty)
        XCTAssertEqual(smartResults.first?.url, "https://example.com/c",
                       "Video clip should rank first in smart sort")

        // Newest sort: most recently saved (clipB) should be first
        let newestResults = try await idx.search(query: "", filter: .all, sort: .newest)
        XCTAssertEqual(newestResults.first?.url, "https://example.com/b",
                       "Most recent clip should rank first in newest sort")

        let byMediaCount = try await idx.search(query: " ", filter: .withMedia, sort: .mostMedia)
        XCTAssertEqual(byMediaCount.map(\.id), [clipB.id, clipC.id])
    }

    func testSearchRelevanceWinsOverSmartScoreAndBreaksTies() async throws {
        let dir = try makeTempDir()
        let index = try SearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite"))
        let date = Date(timeIntervalSinceNow: -100)
        let titleMatch = Clip(url: "https://example.com/a", title: "needle", savedAt: date, notes: "note")
        let notesMatch = Clip(url: "https://example.com/b", title: "title", savedAt: date, notes: "needle", isFavorite: true)
        let favoriteTitleMatch = Clip(
            url: "https://example.com/c", title: "needle", savedAt: date, notes: "note", isFavorite: true
        )
        try await index.replaceAll(with: [titleMatch, notesMatch, favoriteTitleMatch])

        let results = try await index.search(query: "needle", sort: .newest)
        XCTAssertEqual(results.map(\.id), [favoriteTitleMatch.id, titleMatch.id, notesMatch.id])
    }

    func testSmartSortBackfillsAnExistingSearchIndex() async throws {
        let dir = try makeTempDir()
        let databaseURL = dir.appendingPathComponent("index.sqlite")
        let index = try SearchIndex(databaseURL: databaseURL)
        let video = ArchivedMedia(
            originalURL: "https://example.com/video.mp4", encryptedFilename: "video.enc",
            mimeType: "video/mp4", kind: .video, byteSize: 1, sha256: "video"
        )
        let older = Clip(
            url: "https://example.com/older", title: "Archive video",
            savedAt: Date(timeIntervalSinceNow: -86_400), media: [video]
        )
        let newer = Clip(url: "https://example.com/newer", title: "New link")
        try await index.replaceAll(with: [older, newer])

        var database: OpaquePointer?
        let openResult = sqlite3_open(databaseURL.path, &database)
        defer { sqlite3_close(database) }
        XCTAssertEqual(openResult, SQLITE_OK)
        let alterResult = sqlite3_exec(database, "ALTER TABLE clips DROP COLUMN smart_base_score;", nil, nil, nil)
        XCTAssertEqual(alterResult, SQLITE_OK)

        let migrated = try SearchIndex(databaseURL: databaseURL)
        let smart = try await migrated.search(query: "")
        XCTAssertEqual(smart.map(\.id), [older.id, newer.id])
        let matching = try await migrated.search(query: "archive")
        XCTAssertEqual(matching.map(\.id), [older.id])
    }

    func testSortPreferenceDefaultsForExistingSettingsAndPersists() throws {
        let legacy = Data("""
        {"customVaultPath":"/tmp/pin-vault","enablePlatformAPIFallbacks":false,"maxImagesPerPost":4}
        """.utf8)
        var preferences = try JSONDecoder().decode(AppPreferences.self, from: legacy)
        XCTAssertEqual(preferences.sortMode, .smart)
        XCTAssertEqual(preferences.customVaultPath, "/tmp/pin-vault")
        XCTAssertFalse(preferences.enablePlatformAPIFallbacks)
        XCTAssertEqual(preferences.maxImagesPerPost, 4)

        preferences.sortMode = .mostMedia
        let saved = try JSONEncoder().encode(preferences)
        XCTAssertEqual(try JSONDecoder().decode(AppPreferences.self, from: saved).sortMode, .mostMedia)
    }
}
