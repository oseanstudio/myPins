// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
import AVFoundation
@testable import MyPinsCore

final class StreamCaptureTests: XCTestCase {
    private let base = URL(string: "https://media.example.org/stream/")!
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/HLS")

    func testStreamDiscovery() {
        let html = #"<video><source src="test.m3u8" type="application/x-mpegURL"></video><iframe src="https://customer-demo.cloudflarestream.com/abc123/iframe"></iframe>"#
        let video = HTMLMetadataParser.parse(html: html, baseURL: base).videoURLs
        XCTAssertTrue(video.contains(base.appendingPathComponent("test.m3u8").absoluteString))
        XCTAssertTrue(video.contains("https://customer-demo.cloudflarestream.com/abc123/manifest/video.m3u8"))
    }

    func testClearVODBecomesOfflineMovie() async throws {
        let http = MockHTTPClient()
        let root = base.appendingPathComponent("master.m3u8")
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=110000,CODECS=\"avc1.64001e,mp4a.40.2\"\ntest.m3u8"
        http.responses[root.absoluteString] = HTTPResponseData(data: Data(master.utf8), statusCode: 200,
            mimeType: "application/vnd.apple.mpegurl", finalURL: root)
        for name in ["test.m3u8", "test0.ts", "test1.ts"] {
            let url = base.appendingPathComponent(name)
            http.responses[url.absoluteString] = HTTPResponseData(data: try Data(contentsOf: folder.appendingPathComponent(name)),
                statusCode: 200, mimeType: nil, finalURL: url)
        }
        let extractor = PostExtractor(http: http)
        let draft = try await extractor.extractPost(from: root.absoluteString, options: .init(enablePlatformAPIFallbacks: false))
        XCTAssertEqual(draft.mediaCandidates.first?.kind, .video)
        let preview = await extractor.downloadPreviewMedia(candidates: draft.mediaCandidates, includeStreams: false)
        XCTAssertTrue(preview.isEmpty)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = try EncryptedVault(vaultURL: dir, keyStore: MemoryKeyStore())
        let media = await extractor.downloadAndEncryptMedia(candidates: draft.mediaCandidates, into: vault)
        let item = try XCTUnwrap(media.first)
        XCTAssertEqual(item.mimeType, "video/mp4")
        let data = try await vault.loadMediaData(for: item)
        let file = dir.appendingPathComponent("offline.mp4")
        try data.write(to: file)
        let asset = AVURLAsset(url: file)
        let length = try await asset.load(.duration).seconds
        XCTAssertEqual(length, 2, accuracy: 0.4)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
        let frame = try await AVAssetImageGenerator(asset: asset).image(at: CMTime(seconds: 1.5, preferredTimescale: 600))
        XCTAssertEqual(frame.image.width, 96)
        let limited = await extractor.downloadPreviewMedia(candidates: draft.mediaCandidates, options: .init(maxMediaBytes: 12000))
        XCTAssertTrue(limited.isEmpty)
    }

    func testUnsupportedPlaylistsDoNotBecomeFakeMovies() async throws {
        let http = MockHTTPClient()
        let url = base.appendingPathComponent("test.m3u8")
        for rows in ["#EXTINF:5,\none.ts", "#EXT-X-KEY:METHOD=AES-128,URI=\"private\"\n#EXTINF:5,\none.ts\n#EXT-X-ENDLIST",
                     "#EXTINF:1,\nfile:///tmp/test.ts\n#EXT-X-ENDLIST", "#EXTINF:1,\nhttps://127.0.0.1/data\n#EXT-X-ENDLIST"] {
            http.responses[url.absoluteString] = HTTPResponseData(data: Data(("#EXTM3U\n"+rows).utf8), statusCode: 200,
                mimeType: "video/mp2t", finalURL: url)
            let result = await PostExtractor(http: http).downloadPreviewMedia(candidates: [.init(url: url.absoluteString, kind: .video)])
            XCTAssertTrue(result.isEmpty)
        }
    }
}