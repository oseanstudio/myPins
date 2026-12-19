// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import JavaScriptCore
@preconcurrency import AVFoundation

/// Local mux.js code runs in a fresh JSContext with only typed arrays as inputs.
/// Playlist URLs, titles and server-supplied scripts never enter the evaluator.
final class TransportMux {
    private let context: JSContext
    private let converter: JSValue
    private let limit: Int

    init(limit: Int) throws {
        guard let js = JSContext() else { throw StreamError.invalid }
        self.context = js
        self.limit = limit
        js.evaluateScript("var window = globalThis;")
        for name in ["mux.min", "convert"] {
            let path = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "StreamSupport")
                ?? Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "StreamSupport")
            guard let path else { throw StreamError.invalid }
            js.evaluateScript(try String(contentsOf: path, encoding: .utf8))
            guard js.exception == nil else { throw StreamError.invalid }
        }
        guard let value = js.objectForKeyedSubscript("newConversion")?.call(withArguments: [limit]),
              value.isObject, js.exception == nil else { throw StreamError.invalid }
        self.converter = value
    }

    func push(_ bytes: Data) throws {
        let ref = context.jsGlobalContextRef
        guard bytes.first == 0x47, bytes.count % 188 == 0,
              let array = JSObjectMakeTypedArray(ref, kJSTypedArrayTypeUint8Array, bytes.count, nil),
              let input = JSValue(jsValueRef: array, in: context),
              let address = JSObjectGetTypedArrayBytesPtr(ref, array, nil) else { throw StreamError.invalid }
        bytes.copyBytes(to: address.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        let result = converter.invokeMethod("add", withArguments: [input])
        guard result?.isNumber == true, context.exception == nil else { throw StreamError.invalid }
    }

    func finish() throws -> Data {
        let ref = context.jsGlobalContextRef
        guard let result = converter.invokeMethod("finish", withArguments: []), context.exception == nil,
              let array = JSValueToObject(ref, result.jsValueRef, nil) else { throw StreamError.invalid }
        let length = JSObjectGetTypedArrayByteLength(ref, array, nil)
        guard length > 0, length <= limit,
              let address = JSObjectGetTypedArrayBytesPtr(ref, array, nil) else { throw StreamError.invalid }
        return withExtendedLifetime(result) { Data(bytes: address, count: length) }
    }
}

enum StreamMovie {
    /// Keep the encoded tracks intact. Separate audio renditions are joined
    /// without re-encoding and temporary data is scoped to one capture.
    static func assemble(_ video: Data, audio: Data?, limit: Int) async throws -> Data {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let videoURL = root.appendingPathComponent("video.mp4")
        try video.write(to: videoURL)
        let source = AVURLAsset(url: videoURL)
        guard let picture = try await source.loadTracks(withMediaType: .video).first,
              try await source.load(.isPlayable) else { throw StreamError.invalid }
        guard let audio else { return video }
        let audioURL = root.appendingPathComponent("audio.mp4")
        try audio.write(to: audioURL)
        let sound = AVURLAsset(url: audioURL)
        guard let track = try await sound.loadTracks(withMediaType: .audio).first else { throw StreamError.invalid }
        let movie = AVMutableComposition()
        for (type, input) in [(AVMediaType.video, picture), (.audio, track)] {
            guard let output = movie.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw StreamError.invalid }
            let range = try await input.load(.timeRange)
            try output.insertTimeRange(range, of: input, at: .zero)
            if type == .video { output.preferredTransform = try await input.load(.preferredTransform) }
        }
        try Task.checkCancellation()
        let target = root.appendingPathComponent("combined.mp4")
        guard let exporter = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough)
            else { throw StreamError.invalid }
        exporter.outputURL = target
        exporter.outputFileType = .mp4
        await exporter.export()
        guard exporter.status == .completed,
              let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit
            else { throw StreamError.invalid }
        return try Data(contentsOf: target)
    }
}