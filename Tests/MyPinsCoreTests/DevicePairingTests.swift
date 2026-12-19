// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import MyPinsCore

final class DevicePairingTests: XCTestCase, @unchecked Sendable {
    func testApprovalIsPrivateAndBoundToOneRequest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try await DevicePairing(in: folder)
        let second = try await DevicePairing(in: folder)
        let pending = try await DeviceRequest.pending(in: folder)
        XCTAssertEqual(pending.count, 2)
        let item = try XCTUnwrap(pending.first { $0.id == first.request.id })
        let key = Data(repeating: 42, count: 32)
        try await item.approve(key.base64EncodedString())
        let result = try await first.approvedKey()
        XCTAssertEqual(result, key.base64EncodedString())
        let sealed = try Data(contentsOf: folder.appendingPathComponent(item.id + ".approval"))
        XCTAssertNil(sealed.range(of: key))
        try sealed.write(to: folder.appendingPathComponent(second.request.id + ".approval"))
        do {
            _ = try await second.approvedKey()
            XCTFail("Another device opened the approval")
        } catch {}
        await first.request.finish()
        await second.request.finish()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testPairedMirrorWorksBeforeCloudReplyArrives() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mirror = root.appendingPathComponent("paired")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try await DevicePairing(in: root)
        try session.publishRequest(in: mirror)
        let requests = try await DeviceRequest.pending(in: mirror)
        let request = try XCTUnwrap(requests.first)
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        try await request.approve(key)
        let cloud = try await session.approvedKey()
        XCTAssertNil(cloud)
        let result = try await session.approvedKey(mirror: mirror, localOnly: true)
        XCTAssertEqual(result, key)
        let consumed = try await session.approvedKey(mirror: mirror)
        XCTAssertNil(consumed)
    }

    func testStaleRequestsAreHidden() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await DevicePairing(in: folder)
        let url = folder.appendingPathComponent(session.request.id + ".request")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -1800)], ofItemAtPath: url.path)
        let pending = try await DeviceRequest.pending(in: folder)
        XCTAssertTrue(pending.isEmpty)
    }
}
