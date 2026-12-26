// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import XCTest
@testable import MyPinsCore

final class AppUpdateReleaseTests: XCTestCase {
    private let contents = Data("installer contents".utf8)

    func testOnlyNewerStableVersionsAreOffered() throws {
        let current = try XCTUnwrap(AppVersion("0.9.0"))
        for tag in ["v0.9.0", "v0.8.9"] {
            XCTAssertNil(try AppUpdateRelease.parse(metadata(tag: tag), newerThan: current))
        }
        XCTAssertNil(try AppUpdateRelease.parse(metadata(tag: "v1.0.0-rc.1", prerelease: true), newerThan: current))
        XCTAssertNil(try AppUpdateRelease.parse(metadata(tag: "v1.0.0", draft: true), newerThan: current))
        XCTAssertEqual(try AppUpdateRelease.parse(metadata(tag: "v0.10.0"), newerThan: current)?.version.description, "0.10.0")
        XCTAssertNil(AppVersion("01.2.3"))
        XCTAssertNil(AppVersion("1.2.3-rc"))
    }

    func testRollbackOffersOnlyTheClosestCompatibleStableRelease() throws {
        func feed(_ entries: Data...) throws -> Data {
            try JSONSerialization.data(withJSONObject: entries.map { try JSONSerialization.jsonObject(with: $0) })
        }
        let current = try XCTUnwrap(AppVersion("0.6.43"))
        let previous = try AppUpdateRelease.parsePrevious(feed(
            metadata(tag: "v0.6.40"), metadata(tag: "v0.6.41"), metadata(tag: "v0.6.42"),
            metadata(tag: "v0.6.43"), metadata(tag: "v0.6.44"), metadata(tag: "ios-v0.6.42"),
            metadata(tag: "v0.6.42", draft: true), metadata(tag: "v0.6.42", prerelease: true)), before: current)
        XCTAssertEqual(previous?.version.description, "0.6.42")
        XCTAssertNil(try AppUpdateRelease.parsePrevious(feed(metadata(tag: "v0.6.40")), before: current))
        XCTAssertThrowsError(try AppUpdateRelease.parsePrevious(
            feed(metadata(tag: "v0.6.42", digest: "bad")), before: current))
        XCTAssertNil(try AppUpdateRelease.parse(metadata(tag: "v0.6.42"), newerThan: current))
    }

    func testReleaseRequiresTheUploadedUniversalInstallerAndDigest() throws {
        let current = try XCTUnwrap(AppVersion("0.1.0"))
        XCTAssertThrowsError(try AppUpdateRelease.parse(metadata(name: "some-other.dmg"), newerThan: current))
        XCTAssertThrowsError(try AppUpdateRelease.parse(metadata(state: "new"), newerThan: current))
        XCTAssertThrowsError(try AppUpdateRelease.parse(metadata(digest: "sha256:abcd"), newerThan: current))
    }

    func testDownloadMustMatchSizeAndSHA256() throws {
        let release = try XCTUnwrap(AppUpdateRelease.parse(metadata(), newerThan: try XCTUnwrap(AppVersion("0.1.0"))))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try contents.write(to: file)
        try release.verifyDownload(at: file)

        try Data(repeating: 0, count: contents.count).write(to: file)
        XCTAssertThrowsError(try release.verifyDownload(at: file))
        try Data().write(to: file)
        XCTAssertThrowsError(try release.verifyDownload(at: file))
    }

    func testSavingDownloadRequiresAnExplicitReplacementAndValidContents() throws {
        let release = try XCTUnwrap(AppUpdateRelease.parse(metadata(), newerThan: try XCTUnwrap(AppVersion("0.1.0"))))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let download = directory.appendingPathComponent("download.tmp")
        let destination = directory.appendingPathComponent("myPins.dmg")
        let existing = Data("existing installer".utf8)
        try existing.write(to: destination)
        try contents.write(to: download)
        XCTAssertThrowsError(try release.saveDownload(at: download, to: destination, replacingExisting: false))
        XCTAssertEqual(try Data(contentsOf: destination), existing)

        try Data(repeating: 0, count: contents.count).write(to: download)
        XCTAssertThrowsError(try release.saveDownload(at: download, to: destination, replacingExisting: true))
        XCTAssertEqual(try Data(contentsOf: destination), existing)

        try contents.write(to: download)
        try release.saveDownload(at: download, to: destination, replacingExisting: true)
        XCTAssertEqual(try Data(contentsOf: destination), contents)
    }

    func testMobileFeedUsesNewestPublishedIPAOnly() throws {
        func feed(_ items: Data...) throws -> Data {
            try JSONSerialization.data(withJSONObject: items.map { try JSONSerialization.jsonObject(with: $0) })
        }
        let name = AppUpdateRelease.mobileAsset
        let good = try metadata(tag: "ios-v0.10.0", prerelease: true, name: name)
        let release = try AppUpdateRelease.parseMobile(feed(
            metadata(tag: "v2.0.0"), good, metadata(tag: "ios-v0.9.9", name: name),
            metadata(tag: "ios-v0.11.0", draft: true, name: name)))
        XCTAssertEqual(release.version.description, "0.10.0")
        XCTAssertEqual(release.downloadURL.absoluteString, "https://github.com/oseanstudio/myPins/releases/download/ios-v0.10.0/myPins-iOS-LiveContainer.ipa")
        XCTAssertThrowsError(try AppUpdateRelease.parseMobile(feed(metadata(tag: "ios-v1.0.0"))))
        XCTAssertThrowsError(try AppUpdateRelease.parseMobile(feed(good, metadata(tag: "ios-v1.0.0", name: name, digest: "bad"))))
    }

    private func metadata(
        tag: String = "v0.2.0", draft: Bool = false, prerelease: Bool = false,
        name: String = AppUpdateRelease.assetName, state: String = "uploaded", digest: String? = nil
    ) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease,
            "assets": [
                ["name": name, "state": state, "size": contents.count,
                 "digest": digest ?? "sha256:\(VaultCrypto.sha256Hex(contents))"],
            ],
        ])
    }
}
