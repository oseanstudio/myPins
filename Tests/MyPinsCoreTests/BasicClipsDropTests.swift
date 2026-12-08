// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import XCTest
@testable import MyPinsCore

final class BasicClipsDropTests: XCTestCase {
    func testWebURLHandoffRequiresTheInstalledAppAmongTheRegisteredHandlers() {
        let basicClips = URL(fileURLWithPath: "/Applications/BasicClips.app", isDirectory: true)
        let otherCopy = URL(fileURLWithPath: "/tmp/BasicClips.app", isDirectory: true)
        let browser = URL(fileURLWithPath: "/Applications/Browser.app", isDirectory: true)
        XCTAssertFalse(BasicClipsDrop.lists(basicClips, in: [browser, otherCopy]))
        XCTAssertTrue(BasicClipsDrop.lists(basicClips, in: [browser, basicClips]))
    }

    func testBookmarkHandoffRequiresExplicitLinkFileSupport() {
        XCTAssertFalse(BasicClipsDrop.declaresWebLocation(in: [
            ["CFBundleTypeRole": "Viewer", "LSItemContentTypes": ["public.data", "public.url"]],
            ["CFBundleTypeRole": "Viewer", "CFBundleTypeExtensions": ["*"]],
            ["CFBundleTypeRole": "None", "CFBundleTypeExtensions": ["webloc"]]
        ]))
        XCTAssertTrue(BasicClipsDrop.declaresWebLocation(in: [
            ["CFBundleTypeRole": "Viewer", "LSItemContentTypes": ["com.apple.web-internet-location"]]
        ]))
        XCTAssertTrue(BasicClipsDrop.declaresWebLocation(in: [
            ["CFBundleTypeRole": "Viewer", "CFBundleTypeExtensions": ["webloc"]]
        ]))
    }

    func testBookmarkPreservesTheOriginalLink() throws {
        let link = try XCTUnwrap(URL(string: "https://example.com/posts/77?q=a%2Fb&ref=1#image"))
        let data = try BasicClipsDrop.webLocationData(for: link)
        let contents = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        XCTAssertEqual(contents as? [String: String], ["URL": link.absoluteString])
    }
}
