// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
import AVFoundation
@testable import MyPinsCore

final class StreamCaptureTests: XCTestCase {
    private let base = URL(string: "https://media.example.org/stream/")!
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/HLS")

    func testTimelineSwitchesBetweenSeekingAndRelativeFrames() {
        var scrub = MovieScrub(rate: 1.5)
        XCTAssertEqual(scrub.move(x: -10, width: 200, duration: 10, precision: false), .seek(0))
        XCTAssertEqual(scrub.move(x: 80, width: 200, duration: 10, precision: false), .seek(4))
        XCTAssertEqual(scrub.move(x: 80, width: 200, duration: 10, precision: true), .hold)
        XCTAssertEqual(scrub.move(x: 85, width: 200, duration: 10, precision: true), .hold)
        XCTAssertEqual(scrub.move(x: 87, width: 200, duration: 10, precision: true), .step(1))
        XCTAssertEqual(scrub.move(x: 74, width: 200, duration: 10, precision: true), .step(-2))
        XCTAssertEqual(scrub.move(x: 250, width: 200, duration: 10, precision: false), .seek(9.999))
        XCTAssertEqual(scrub.move(x: 40, width: 200, duration: 10, precision: true), .hold)
        XCTAssertEqual(scrub.initialRate, 1.5)
        var paused = MovieScrub(rate: 0)
        XCTAssertEqual(paused.move(x: 50, width: 0, duration: 10, precision: true), .hold)
        XCTAssertEqual(paused.move(x: 50, width: 160, duration: .nan, precision: false), .hold)
        XCTAssertEqual(paused.initialRate, 0)
    }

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

    func testFragmentedVideoWithSeparateAudio() async throws {
        let http = MockHTTPClient()
        func register(_ path: String, _ data: Data) {
            let url = base.appendingPathComponent(path)
            http.responses[url.absoluteString] = HTTPResponseData(data: data, statusCode: 200, mimeType: nil, finalURL: url)
        }
        for track in ["a","v"] {
            let file = try Data(contentsOf: folder.appendingPathComponent(track + ".mp4"))
            let split = try XCTUnwrap(file.range(of: Data("moof".utf8))).lowerBound - 4
            register(track + ".init", file.prefix(split))
            register(track + ".m4s", Data(file.dropFirst(split)))
            let list = "#EXTM3U\n#EXT-X-MAP:URI=\"\(track).init\"\n#EXTINF:2,\n\(track).m4s\n#EXT-X-ENDLIST"
            register(track + ".m3u8", Data(list.utf8))
        }
        let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="stereo",DEFAULT=YES,URI="a.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=100000,AUDIO="stereo"
        v.m3u8
        """
        let source = HTTPResponseData(data: Data(master.utf8), statusCode: 200, mimeType: nil, finalURL: base)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let movie = try await StreamCapture(http: http, limit: 100000).movie(source)
        try movie.write(to: file)
        await MainActor.run {
            let handoff = PreviewPlayback()
            let id = UUID()
            let player = AVPlayer(url: file)
            player.isMuted = true
            let now = ContinuousClock.now
            handoff.start(id, player: player)
            handoff.stop(id, player: player, now: now)
            XCTAssertEqual(handoff.take(id, now: now)?.muted, true)
            XCTAssertNil(handoff.take(id))
            handoff.start(id, player: player)
            handoff.stop(id, player: player, now: now)
            XCTAssertNil(handoff.take(id, now: now.advanced(by: .seconds(4))))
            handoff.start(id, player: player)
            handoff.clear()
            XCTAssertNil(handoff.take(id))
        }
        let still = try await MovieStill.png(url: file, at: CMTime(seconds: 1, preferredTimescale: 600))
        XCTAssertEqual(Array(still.prefix(8)), [137,80,78,71,13,10,26,10])
        let asset = AVURLAsset(url: file)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(video.count, 1)
        let length = try await asset.load(.duration).seconds
        XCTAssertEqual(length, 2, accuracy: 0.4)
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