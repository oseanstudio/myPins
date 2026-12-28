// SPDX-License-Identifier: AGPL-3.0-or-later
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// Absolute drags seek in seconds. Fine drags use the asset's actual frames,
/// including variable-rate media, and never jump when the modifier changes.
struct MovieScrub {
    enum Action: Equatable { case seek(Double), step(Int), hold }
    private var anchor: CGFloat?
    private(set) var fine = false
    let initialRate: Float

    init(rate: Float) { initialRate = rate }

    mutating func move(x: CGFloat, width: CGFloat, duration: Double, precision: Bool) -> Action {
        guard duration.isFinite, duration > 0, width.isFinite, width > 0, x.isFinite else { return .hold }
        if precision {
            fine = true
            guard let previous = anchor else { anchor = x; return .hold }
            let steps = Int(min(120, max(-120, (x - previous) / 6)))
            guard steps != 0 else { return .hold }
            anchor = previous + CGFloat(steps) * 6
            return .step(steps)
        }
        fine = false
        anchor = nil
        return .seek(min(max(0, duration - 0.001), duration * max(0, min(1, x / width))))
    }
}

public struct MovieTimeline: View {
    let player: AVPlayer
    let compact: Bool
    @State private var scrub: MovieScrub?
    @State private var target: Double?
    @GestureState private var dragging = false

    public init(_ player: AVPlayer, compact: Bool = false) {
        self.player = player
        self.compact = compact
    }

    private func move(_ value: DragGesture.Value, width: CGFloat) {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 0 else { return }
        if scrub == nil {
            scrub = MovieScrub(rate: player.rate)
            player.pause()
        }
        #if os(macOS)
        let precision = NSEvent.modifierFlags.contains(.shift)
        #else
        let precision = value.translation.height < -32
        #endif
        guard var session = scrub else { return }
        let action = session.move(x: value.location.x, width: width, duration: duration, precision: precision)
        scrub = session
        switch action {
        case .seek(let seconds):
            target = seconds
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        case .step(let count):
            target = nil
            item.step(byCount: count)
        case .hold: break
        }
    }

    private func finish() {
        guard let session = scrub else { return }
        scrub = nil
        target = nil
        if session.initialRate > 0 { player.rate = session.initialRate }
    }

    public var body: some View {
        GeometryReader { proxy in
            TimelineView(.periodic(from: .now, by: 1.0 / 12)) { _ in
                let seconds = target ?? player.currentTime().seconds
                let length = player.currentItem?.duration.seconds ?? 0
                let progress = length.isFinite && length > 0 && seconds.isFinite ? max(0, min(1, seconds / length)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(compact ? Color.black.opacity(0.55) : Color.secondary.opacity(0.25))
                    Capsule().fill(compact ? Color.white : Color.accentColor)
                        .frame(width: proxy.size.width * progress)
                    if !compact || dragging {
                        Circle().fill(compact ? Color.white : Color.accentColor)
                            .frame(width: 10, height: 10)
                            .offset(x: max(0, proxy.size.width - 10) * progress)
                    }
                }
                .frame(height: compact && !dragging ? 3 : 5)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if scrub?.fine == true {
                        Image(systemName: "film").padding(5).background(.regularMaterial, in: Capsule()).offset(y: -20)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Video timeline")
                .accessibilityValue(Text(progress.formatted(.percent.precision(.fractionLength(0)))))
                .accessibilityAdjustableAction { direction in
                    player.pause()
                    player.currentItem?.step(byCount: direction == .increment ? 1 : -1)
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { move($0, width: proxy.size.width) }
                .onEnded { _ in finish() })
        }
        #if os(macOS)
        .frame(height: compact ? 18 : 22)
        .help("Drag to seek. Hold Shift to step through frames.")
        #else
        .frame(height: compact ? 32 : 40)
        .accessibilityHint("Slide up while dragging to step through frames.")
        #endif
        .onChange(of: dragging) { _, active in if !active { finish() } }
        .onDisappear { scrub = nil; target = nil }
    }
}

enum MovieStill {
    static func previewTime(_ position: CGFloat, duration: Double) -> CMTime? {
        guard position.isFinite, duration.isFinite, duration > 0 else { return nil }
        let second = min(max(0, duration - 0.001), max(0, min(1, position)) * duration)
        return CMTime(seconds: second, preferredTimescale: 600)
    }

    static func cover(url: URL, seconds: Double?) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: seconds ?? 0, preferredTimescale: 600)
        let first = try? await generator.image(at: time).image
        guard !Task.isCancelled else { return nil }
        if let first, seconds != nil || hasVisibleDetail(first) { return first }

        if seconds == nil, let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 {
            // Favor the earliest visible scene. Cap sampling for long movies
            // and scale it down for short loops.
            for fraction in [0.08, 0.2, 0.4, 0.65] {
                guard !Task.isCancelled else { return nil }
                let position = CMTime(seconds: min(6, duration * fraction), preferredTimescale: 600)
                if let frame = try? await generator.image(at: position).image, hasVisibleDetail(frame) {
                    return frame
                }
                if position.seconds >= 6 { break }
            }
        }
        if let first { return first }
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return try? await generator.image(at: .zero).image
    }

    private static func hasVisibleDetail(_ image: CGImage) -> Bool {
        let side = 16
        guard let sample = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = sample.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        sample.interpolationQuality = .medium
        sample.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        // Preserve low-key images with visible highlights. Ignore isolated
        // compression noise in frames that are otherwise essentially black.
        let count = side * side
        var highlights = 0
        var sum = 0
        for i in 0..<count {
            let level = Int(pixels[i])
            if level >= 36 { highlights += 1 }
            sum += level
        }
        return highlights >= 6 || sum >= count * 14
    }

    static func png(url: URL, at time: CMTime) async throws -> Data {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try png(try await generator.image(at: time).image)
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}
