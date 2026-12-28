// SPDX-License-Identifier: AGPL-3.0-or-later
import AVKit
import SwiftUI

#if os(macOS)
import AppKit

private struct PreviewSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = AVPlayerLayer(player: player)
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
#else
private struct PreviewSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
#endif

/// Keep a short handoff window while the detail view decrypts its copy.
/// The store never retains a player or a decrypted URL.
@MainActor
final class PreviewPlayback {
    struct Position {
        let seconds: Double
        let muted: Bool
        let playing: Bool
    }
    private struct Entry {
        weak var player: AVPlayer?
        var last: Position?
        var expires: ContinuousClock.Instant?
    }
    private var entries: [UUID: Entry] = [:]

    private var paused: [UUID: Entry] = [:]

    func clear() {
        entries.removeAll()
        paused.removeAll()
    }

    func restore(_ id: UUID) {
        guard let player = paused.removeValue(forKey: id)?.player,
              player.currentItem != nil, entries[id] == nil else { return }
        #if os(macOS)
        guard NSApplication.shared.isActive else { return }
        #endif
        start(id, player: player)
        player.play()
    }

    func start(_ id: UUID, player: AVPlayer) {
        entries = entries.filter { $0.value.player != nil || ($0.value.expires ?? .now) > .now }
        entries[id] = Entry(player: player)
    }

    private func position(_ player: AVPlayer) -> Position? {
        let time = player.currentTime().seconds
        guard time.isFinite, time >= 0 else { return nil }
        return Position(seconds: time, muted: player.isMuted, playing: player.rate > 0)
    }

    func stop(_ id: UUID, player: AVPlayer, now: ContinuousClock.Instant = .now) {
        if paused[id]?.player === player { paused[id] = nil }
        guard entries[id]?.player === player else { return }
        entries[id] = Entry(player: nil, last: position(player), expires: now.advanced(by: .seconds(3)))
    }

    func take(_ id: UUID, now: ContinuousClock.Instant = .now) -> Position? {
        guard let entry = entries.removeValue(forKey: id) else { return nil }
        if let player = entry.player {
            let result = position(player)
            if result?.playing == true { paused[id] = entry }
            player.pause()
            return result
        }
        guard let expires = entry.expires, now < expires else { return nil }
        return entry.last
    }
}

/// Only visible, opted-in tiles own a decoder. No preview player is shared
/// between two copies of a tile in Infinity.
public struct MoviePreview: View {
    let playback: PreviewPlayback
    let mediaID: UUID
    let url: URL
    let audible: Bool
    let hoverPosition: CGFloat?
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?
    #if os(macOS)
    @State private var resumeOnActivation = false
    @State private var holdingPreview = false
    #endif

    public init(store: ClipStore, mediaID: UUID, url: URL, audible: Bool, hoverPosition: CGFloat? = nil) {
        playback = store.previewPlayback
        self.mediaID = mediaID
        self.url = url
        self.audible = audible
        self.hoverPosition = hoverPosition
    }

    public var body: some View {
        PreviewSurface(player: player)
            .background(.black)
            .allowsHitTesting(false)
            .overlay(alignment: .bottom) {
                MovieTimeline(player, compact: true).padding(.horizontal, 6)
            }
            .onChange(of: audible, initial: true) { _, value in player.isMuted = !value }
            .onAppear {
                guard looper == nil else { return }
                player.isMuted = !audible
                looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
                playback.start(mediaID, player: player)
                #if os(macOS)
                resumeOnActivation = !NSApplication.shared.isActive
                if !resumeOnActivation { player.play() }
                #else
                player.play()
                #endif
            }
            #if os(macOS)
            .task(id: hoverPosition) {
                guard let hoverPosition else {
                    if holdingPreview && NSApplication.shared.isActive { player.play() }
                    holdingPreview = false
                    return
                }
                await seekPreview(hoverPosition)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                guard looper != nil else { return }
                resumeOnActivation = player.timeControlStatus != .paused
                player.pause()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                guard looper != nil, resumeOnActivation else { return }
                resumeOnActivation = false
                player.play()
            }
            #endif
            .onDisappear {
                playback.stop(mediaID, player: player)
                player.pause()
                looper?.disableLooping()
                player.removeAllItems()
                looper = nil
            }
    }
    #if os(macOS)
    private func seekPreview(_ fraction: CGFloat) async {
        guard let item = player.currentItem, NSApplication.shared.isActive else { return }
        player.pause()
        holdingPreview = true
        let duration = item.duration.seconds
        let length = duration.isFinite ? duration : (try? await item.asset.load(.duration).seconds) ?? 0
        guard !Task.isCancelled, item === player.currentItem, length.isFinite, length > 0 else { return }
        item.cancelPendingSeeks()
        let seconds = min(max(0, length - 0.001), max(0, min(1, fraction)) * length)
        let tolerance = CMTime(seconds: min(0.08, length * 0.01), preferredTimescale: 600)
        await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
    }
    #endif

}

#if os(iOS)
public struct TouchMoviePreview: ViewModifier {
    @ObservedObject var store: ClipStore
    let media: ArchivedMedia?
    let captionHeight: CGFloat
    @Environment(\.scenePhase) private var phase
    @State private var playing = false
    @State private var audible = false
    @State private var file: URL?
    @State private var failed = false

    public init(store: ClipStore, clip: Clip, captions: Bool) {
        self.store = store
        media = clip.media.first { $0.kind == .video }
        captionHeight = (captions ? 36 : 0) + (clip.previewAddress == nil ? 0 : 30)
    }

    public func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if let media, !store.selecting, phase == .active, store.isUnlocked {
                ZStack(alignment: .topTrailing) {
                    if playing, let file {
                        MoviePreview(store: store, mediaID: media.id, url: file, audible: audible).id(file)
                    }
                    HStack(spacing: 4) {
                        if playing && file != nil {
                            Button { audible.toggle() } label: {
                                Image(systemName: audible ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            }.accessibilityLabel(LocalizedStringKey(audible ? "Mute" : "Unmute"))
                        }
                        Button {
                            playing.toggle()
                            if !playing { file = nil; audible = false }
                        } label: {
                            if playing && file == nil {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: playing ? "xmark" : failed ? "arrow.clockwise" : "play.fill")
                            }
                        }.accessibilityLabel(LocalizedStringKey(playing ? "Close Preview" : "Play Preview"))
                    }
                    .font(.caption.bold()).foregroundStyle(.white)
                    .buttonStyle(.borderless).padding(10)
                    .background(.black.opacity(0.65), in: Capsule()).padding(5)
                }
                .padding(.bottom, captionHeight)
                .task(id: playing ? media.id : nil) {
                    guard playing else { return }
                    let result = await store.decryptedMediaTempURL(for: media)
                    guard !Task.isCancelled, store.isUnlocked else { return }
                    file = result
                    failed = result == nil
                    if failed { playing = false }
                }
                .onDisappear { playing = false; file = nil; audible = false }
            }
        }
    }
}
#endif
