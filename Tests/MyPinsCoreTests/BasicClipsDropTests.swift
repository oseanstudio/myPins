// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import CoreServices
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

    @MainActor
    func testNativeDeliveryOpensARegisteredAppWithTheExactURL() async throws {
        let files = FileManager.default
        let id = UUID().uuidString.lowercased()
        let directory = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("mypins-handoff-\(id)", isDirectory: true)
        let app = directory.appendingPathComponent("Receiver.app", isDirectory: true)
        let bundleID = "org.mypins.tests.receiver.\(id)"
        let scheme = "mypins-test-\(id)"
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/Receiver")
        let result = directory.appendingPathComponent("received-link.txt")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            for receiver in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                receiver.terminate()
            }
            try? files.removeItem(at: directory)
        }

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": "Receiver",
            "CFBundleName": "myPins Test Receiver",
            "CFBundlePackageType": "APPL",
            "LSUIElement": true,
            "CFBundleURLTypes": [[
                "CFBundleURLName": bundleID,
                "CFBundleTypeRole": "Viewer",
                "CFBundleURLSchemes": [scheme]
            ]]
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let source = directory.appendingPathComponent("main.swift")
        try """
        import AppKit

        class Receiver: NSObject, NSApplicationDelegate {
            func applicationDidFinishLaunching(_ notification: Notification) {
                let ready = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("ready")
                try? Data().write(to: ready, options: .atomic)
            }

            func application(_ application: NSApplication, open urls: [URL]) {
                guard let incoming = urls.first else { return }
                let result = Bundle.main.bundleURL.deletingLastPathComponent()
                    .appendingPathComponent("received-link.txt")
                try? incoming.absoluteString.write(to: result, atomically: true, encoding: .utf8)
            }
        }

        let app = NSApplication.shared
        let receiver = Receiver()
        app.delegate = receiver
        withExtendedLifetime(receiver) { app.run() }
        """.write(to: source, atomically: true, encoding: .utf8)
        try runTool("/usr/bin/xcrun", ["swiftc", source.path, "-o", executable.path])
        try runTool("/usr/bin/codesign", ["--force", "--sign", "-", app.path])

        XCTAssertEqual(LSRegisterURL(app as CFURL, true), 0)
        let link = try XCTUnwrap(URL(string: "\(scheme)://clip/77?q=a%2Fb&source=mypins#preview"))
        XCTAssertTrue(BasicClipsDrop.canOpen(link, with: app))
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let running = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
        // LaunchServices can return before the test receiver accepts events.
        let ready = directory.appendingPathComponent("ready")
        for _ in 0..<100 {
            if files.fileExists(atPath: ready.path) || running.isTerminated { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(files.fileExists(atPath: ready.path))
        XCTAssertFalse(running.isTerminated)
        let receipt = try await BasicClipsDrop.send(link, to: app)
        XCTAssertEqual(receipt, .handedOff)
        // LaunchServices may defer the first launch on a busy build host.
        // Keep the exact URL assertion and exit as soon as the receiver writes.
        for _ in 0..<300 {
            if files.fileExists(atPath: result.path) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), link.absoluteString)
    }

    private func runTool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(path) failed to prepare the test receiver.")
    }
}
