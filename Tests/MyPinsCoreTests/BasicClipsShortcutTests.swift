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
}
