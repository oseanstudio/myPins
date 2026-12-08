// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import XCTest
@testable import MyPinsCore

final class BasicClipsShortcutTests: XCTestCase {
    func testOnlyOriginalWebLinksAreEligible() {
        let rawURL = "https://example.com/post?a=1&b=2#section"
        XCTAssertEqual(BasicClipsShortcut.webURL(for: Clip(url: rawURL))?.absoluteString, rawURL)
        for value in ["https://clipboard.local/image", "file:///tmp/image.png", "https://", "https://user:pass@example.com/"] {
            XCTAssertNil(BasicClipsShortcut.webURL(for: Clip(url: value)), value)
        }
    }

    func testWebPostsSendOnlyUserAttachedImagesSeparately() {
        let fetchedImage = ArchivedMedia(
            originalURL: "https://example.com/post-image.jpg", encryptedFilename: "web.media.enc",
            mimeType: "image/jpeg", byteSize: 10, sha256: "web"
        )
        let pastedImage = ArchivedMedia(
            originalURL: Clip.pastedImageSource, encryptedFilename: "pasted.media.enc",
            mimeType: "image/png", byteSize: 10, sha256: "pasted"
        )
        let post = Clip(url: "https://example.com/post", media: [fetchedImage, pastedImage])
        XCTAssertEqual(BasicClipsShortcut.imagesToSend(for: post), [pastedImage])
        let imagePin = Clip(url: Clip.clipboardImageURL, media: [pastedImage])
        XCTAssertEqual(BasicClipsShortcut.imagesToSend(for: imagePin), [pastedImage])
    }

    func testShortcutReceivesOnlyTheOriginalURLAndReportsFailure() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("shortcuts-fixture")
        let script = """
        #!/bin/sh
        test "$#" -eq 4 &&
        test "$1" = run &&
        test "$2" = "myPins to BasicClips" &&
        test "$3" = --input-path &&
        test "$(cat "$4")" = 'https://example.com/post?a=1&b=2#section'
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let expected = try XCTUnwrap(URL(string: "https://example.com/post?a=1&b=2#section"))
        try await BasicClipsShortcut.send(expected, using: executable)

        let other = try XCTUnwrap(URL(string: "https://example.com/other"))
        do {
            try await BasicClipsShortcut.send(other, using: executable)
            XCTFail("Expected a failed Shortcut to report its error.")
        } catch BasicClipsShortcut.ShortcutError.failed {
            // The local pin remains saved and the handoff reports the shortcut failure.
        }
    }

    func testImageUsesAFileAndRequiresAnExplicitConfirmation() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("shortcuts-fixture")
        let script = """
        #!/bin/sh
        if test "$1" = list; then
            printf '%s\\n' 'myPins to BasicClips' 'myPins Image to BasicClips'
            exit 0
        fi
        test "$#" -eq 6 && test "$1" = run &&
        test "$2" = "myPins Image to BasicClips" &&
        test "$3" = --input-path && test "$5" = --output-type &&
        test "$6" = public.utf8-plain-text || exit 1
        case "$4" in
            */Image.png) ;;
            *) exit 1 ;;
        esac
        if test "$(cat "$4")" = 'exact archived bytes'; then
            printf '%s\\n' 'mypins-image-saved'
        fi
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let shortcuts = try await BasicClipsShortcut.installedShortcuts(using: executable)
        XCTAssertEqual(shortcuts, [BasicClipsShortcut.name, BasicClipsShortcut.imageName])
        try await BasicClipsShortcut.sendImage(
            Data("exact archived bytes".utf8), filenameExtension: "png", using: executable
        )
        do {
            try await BasicClipsShortcut.sendImage(
                Data("unconfirmed image".utf8), filenameExtension: "png", using: executable
            )
            XCTFail("Expected a successful command without a save receipt to remain unconfirmed.")
        } catch BasicClipsShortcut.ShortcutError.unconfirmedImage {
            // A successful command alone is insufficient for file-only captures.
        }
    }

    func testReceiptsKeepPartialTransfersSeparateAcrossRestarts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let receipts = BasicClipsReceipts(directory: directory)
        let url = try XCTUnwrap(URL(string: "https://example.com/pin"))
        let link = BasicClipsDeliveryID.link(url)
        let image = BasicClipsDeliveryID.image(VaultCrypto.sha256Hex(Data("image".utf8)))

        let startedLink = try await receipts.begin(link)
        XCTAssertTrue(startedLink)
        try await receipts.finish(link, as: .saved)
        let startedImage = try await receipts.begin(image)
        XCTAssertTrue(startedImage)

        let reopened = BasicClipsReceipts(directory: directory)
        let savedLink = try await reopened.state(for: link)
        let interruptedImage = try await reopened.state(for: image)
        XCTAssertEqual(savedLink, .saved)
        XCTAssertEqual(interruptedImage, .inFlight)
        let duplicate = try await reopened.begin(image)
        XCTAssertFalse(duplicate)

        try await reopened.releaseAfterFailure(image)
        let retryClaim = try await reopened.begin(image)
        XCTAssertTrue(retryClaim)
        try await reopened.finish(image, as: .handedOff)
        let handedOff = try await receipts.state(for: image)
        XCTAssertEqual(handedOff, .handedOff)
    }

    @MainActor
    func testDroppedFileKeepsItsNameAndContentsForHandoff() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let store = try ClipStore(appSupportDirectory: directory, keyStore: MemoryKeyStore(), httpClient: MockHTTPClient())
        defer { store.cleanupTempMediaFiles() }
        await store.refreshStateFromVault()

        let file = directory.appendingPathComponent("Reference Notes.pdf")
        let bytes = Data("%PDF-1.7\nmyPins attachment fixture\n".utf8)
        try bytes.write(to: file)
        let attachment = try PinAttachment.load(from: file)
        let saved = await store.savePost(rawURL: Clip.clipboardFileURL, attachedFile: attachment)
        let clip = try XCTUnwrap(saved)
        XCTAssertEqual(clip.displayTitle, file.lastPathComponent)
        XCTAssertNil(BasicClipsShortcut.webURL(for: clip))

        let archive = try await store.basicClipsArchive()
        let media = try XCTUnwrap(archive?.clips.first?.media.first)
        XCTAssertEqual(media.kind, .document)
        XCTAssertEqual(media.mimeType, "application/pdf")
        XCTAssertEqual(media.originalURL, Clip.attachmentFileSource)
        XCTAssertEqual(media.filename, file.lastPathComponent)
        let exportedFile = await store.decryptedMediaTempURL(for: media)
        let deliveredFile = try XCTUnwrap(exportedFile)
        XCTAssertEqual(deliveredFile.lastPathComponent, file.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: deliveredFile), bytes)
    }

    @MainActor
    func testBackfillSeesArchivedImagesOutsideTheDisplayedSearch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipStore(
            appSupportDirectory: directory,
            keyStore: MemoryKeyStore(),
            httpClient: MockHTTPClient()
        )
        await store.refreshStateFromVault()

        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let saved = await store.savePost(rawURL: Clip.clipboardImageURL, attachedImageData: bytes)
        XCTAssertNotNil(saved)
        store.searchQuery = "titleThatCannotMatchAnySavedPin"
        try await store.reloadSearchResults()
        XCTAssertTrue(store.clips.isEmpty)

        let archive = try await store.basicClipsArchive()
        let pin = try XCTUnwrap(archive?.clips.first)
        let image = try XCTUnwrap(pin.media.first)
        XCTAssertEqual(pin.id, saved?.id)
        XCTAssertEqual(image.kind, .image)
        XCTAssertNil(BasicClipsShortcut.webURL(for: pin))
        let archivedBytes = try await archive?.vault.loadMediaData(for: image)
        XCTAssertEqual(archivedBytes, bytes)
    }
}
