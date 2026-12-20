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

    func testDASHFileWithSoundAndSizeLimit() async throws {
        let http = MockHTTPClient()
        let url = base.appendingPathComponent("recording.mpd")
        let xml = """
        <MPD mediaPresentationDuration="PT2S"><Period>
          <AdaptationSet mimeType="video/mp4">
            <SegmentTemplate timescale="100" initialization="$RepresentationID$.init" media="$RepresentationID$-$Number%03d$.m4s" duration="200"/>
            <Representation id="large" bandwidth="50000000"/>
            <Representation id="v" bandwidth="80000"/>
          </AdaptationSet>
          <AdaptationSet mimeType="audio/mp4">
            <Representation id="a" bandwidth="60000">
              <SegmentTemplate initialization="a.init" media="a-$Time$.m4s">
                <SegmentTimeline><S t="100" d="2"/></SegmentTimeline>
              </SegmentTemplate>
            </Representation>
          </AdaptationSet>
        </Period></MPD>
        """
        let source = HTTPResponseData(data: Data(xml.utf8), statusCode: 200, mimeType: "application/dash+xml", finalURL: url)
        http.responses[url.absoluteString] = source
        for name in ["a","v"] {
            let file = try Data(contentsOf: folder.appendingPathComponent(name+".mp4"))
            let split = try XCTUnwrap(file.range(of: Data("moof".utf8))).lowerBound - 4
            for (path, data) in [(name+".init", Data(file.prefix(split))), (name == "a" ? "a-100.m4s" : "v-001.m4s", Data(file.dropFirst(split)))] {
                let part = base.appendingPathComponent(path)
                http.responses[part.absoluteString] = HTTPResponseData(data: data, statusCode: 200, mimeType: nil, finalURL: part)
            }
        }
        let extractor = PostExtractor(http: http)
        let draft = try await extractor.extractPost(from: url.absoluteString)
        XCTAssertEqual(draft.mediaCandidates.first?.kind, .video)
        let skipped = await extractor.downloadPreviewMedia(candidates: draft.mediaCandidates, includeStreams: false)
        XCTAssertTrue(skipped.isEmpty)
        let data = try await StreamCapture(http: http, limit: 100000).movie(source)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        let asset = AVURLAsset(url: file)
        let video = try await asset.loadTracks(withMediaType: .video)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertEqual(sound.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.4)
        do {
            _ = try await StreamCapture(http: http, limit: 6500).movie(source)
            XCTFail("Over-budget stream")
        } catch is StreamError {}
    }

    func testDASHChoosesPreferredAudioLanguageBeforeBitrate() {
        let audio = ["de","fr","en"].enumerated().map { index, language in
            DASHManifest.Track(audio: true, language: language, main: index == 0,
                               rate: 500 - index, seconds: 1, parts: [])
        }
        XCTAssertEqual(DASHManifest.preferredAudio(audio, languages: ["en-US", "fr"])?.language, "en")
        XCTAssertEqual(DASHManifest.preferredAudio(audio, languages: ["it"])?.language, "de")
    }

    func testDASHRejectsUnsupportedPresentations() throws {
        let clear = #"<MPD type="static" mediaPresentationDuration="PT4S"><Period><AdaptationSet mimeType="video/mp4"><Representation><BaseURL>file.mp4</BaseURL></Representation></AdaptationSet></Period></MPD>"#
        func parse(_ xml: String) throws -> [DASHManifest.Track] {
            try DASHManifest.tracks(.init(data: Data(xml.utf8), statusCode: 200, mimeType: nil, finalURL: base))
        }
        XCTAssertEqual(try parse(clear).first?.parts.first, base.appendingPathComponent("file.mp4"))
        let html = #"<script>const movie="https://media.example.org/post.mpd"</script>"#
        XCTAssertTrue(HTMLMetadataParser.parse(html: html, baseURL: base).videoURLs.contains("https://media.example.org/post.mpd"))
        for (target, replacement) in [("static","dynamic"), ("<Period>","<Period><ContentProtection/>"),
             ("file.mp4","http://127.0.0.1/file"), ("<MPD","<!DOCTYPE MPD><MPD"),
             ("<Period>","<Period/><Period>"), ("<BaseURL>",#"<SegmentTemplate media="$Time$" initialization="a"><SegmentTimeline><S d="1" r="999999"/></SegmentTimeline></SegmentTemplate><BaseURL>"#)] {
            XCTAssertThrowsError(try parse(clear.replacingOccurrences(of: target, with: replacement)))
        }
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