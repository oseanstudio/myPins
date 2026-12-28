// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import AVFoundation
import AVKit
import MyPinsCore
import SwiftUI

enum MediaDisplayMode {
    case fill
    case fit
}

/// Renders either an image, an animated GIF, or a playable/looping video from raw bytes.
struct RawMediaPreviewView: View {
    @ObservedObject var store: ClipStore
    let data: Data
    let mimeType: String
    let kind: MediaKind
    let cacheKey: String
    var displayMode: MediaDisplayMode = .fill
    var showVideoControls: Bool = false

    @State private var isMuted: Bool = true
    @State private var checkedVideoURL: URL?
    @State private var isPlayable = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.08)

            if kind == .video || mimeType.lowercased().hasPrefix("video/") {
                if let fileURL = store.tempMediaURL(for: data, mimeType: mimeType, cacheKey: cacheKey) {
                    Group {
                        if checkedVideoURL != fileURL {
                            ProgressView().controlSize(.small)
                        } else if isPlayable {
                            VideoPlayerContainer(
                                url: fileURL,
                                showControls: showVideoControls,
                                isMuted: isMuted,
                                displayMode: displayMode
                            )
                            .overlay(alignment: .bottomTrailing) {
                                if !showVideoControls {
                                    videoOverlayControls
                                }
                            }
                        } else {
                            Label("Playback unavailable", systemImage: "video.slash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .task(id: fileURL) {
                        let playable = (try? await AVURLAsset(url: fileURL).load(.isPlayable)) ?? false
                        guard !Task.isCancelled else { return }
                        isPlayable = playable
                        checkedVideoURL = fileURL
                    }
                } else {
                    Image(systemName: "video.slash")
                        .foregroundStyle(.secondary)
                }
            } else if mimeType.lowercased() == "image/gif" {
                AnimatedGIFView(data: data)
                    .overlay(alignment: .topLeading) {
                        badgePill("GIF")
                    }
            } else if let nsImage = NSImage(data: data) {
                if displayMode == .fill {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                Image(systemName: kind == .audio ? "waveform" : (kind == .document ? "doc" : "photo"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var videoOverlayControls: some View {
        HStack(spacing: 4) {
            badgePill("VIDEO")
            Button {
                isMuted.toggle()
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.caption2)
                    .padding(5)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(isMuted ? "Unmute preview" : "Mute preview")
        }
        .padding(6)
    }

    private func badgePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .padding(6)
    }
}

/// Decrypts an `ArchivedMedia` item from the E2EE vault and displays it as image, animated GIF, or video.
struct VaultMediaPreviewView: View {
    @ObservedObject var store: ClipStore
    let media: ArchivedMedia
    var displayMode: MediaDisplayMode = .fill
    var showVideoControls: Bool = false

    @State private var bytes: Data?
    @State private var loadFailed = false
    @State private var retryCount = 0

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let bytes {
                RawMediaPreviewView(
                    store: store,
                    data: bytes,
                    mimeType: media.mimeType,
                    kind: media.kind,
                    cacheKey: media.sha256,
                    displayMode: displayMode,
                    showVideoControls: showVideoControls
                )
            } else if loadFailed {
                Button("Retry media") { retryCount += 1 }
                    .controlSize(.small)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: "\(media.sha256)-\(retryCount)") {
            bytes = nil
            loadFailed = false
            let result = try? await store.loadDecryptedMediaBytes(for: media)
            guard !Task.isCancelled else { return }
            bytes = result
            loadFailed = result == nil
        }
    }
}

/// Plays animated GIFs continuously using AppKit's `NSImageView.animates = true`.
struct AnimatedGIFView: NSViewRepresentable {
    let data: Data
    var hoverPosition: CGFloat? = nil

    func makeNSView(context: Context) -> NSImageView {
        let imageView = NSImageView()
        imageView.animates = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.image = NSImage(data: data)
        return imageView
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        if nsView.image == nil {
            nsView.image = NSImage(data: data)
        }
        guard let hoverPosition, let image = nsView.image,
              let bitmap = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
              let count = bitmap.value(forProperty: .frameCount) as? Int, count > 1 else {
            nsView.animates = true
            return
        }
        nsView.animates = false
        let frame = min(count - 1, Int(hoverPosition * CGFloat(count)))
        if bitmap.value(forProperty: .currentFrame) as? Int != frame {
            bitmap.setProperty(.currentFrame, withValue: frame)
            image.recache()
            nsView.needsDisplay = true
        }
    }
}

struct HoverMovie: ViewModifier {
    let store: ClipStore
    let video: ArchivedMedia?
    let pinID: UUID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.galleryIsScrolling) private var scrolling
    @AppStorage("previewOnHover") private var previews = true
    @AppStorage("previewAlways") private var always = false
    @AppStorage("previewSound") private var sound = false
    @AppStorage("previewScrubOnHover") private var scrubOnHover = true
    @State private var width: CGFloat = 0
    @State private var hoverX: CGFloat?
    @State private var hoverPosition: CGFloat?
    @State private var animation: Data?
    @State private var hovered = false
    @State private var file: URL?
    @State private var savingFrame = false
    @State private var captureStatus: String?

    func body(content: Content) -> some View {
        if let video, (previews || always), !reduceMotion, phase == .active, store.isUnlocked, !store.selecting {
            let active = !scrolling && (always || hovered)
            content
                .overlay {
                    if let animation, active {
                        AnimatedGIFView(data: animation, hoverPosition: scrubOnHover ? hoverPosition : nil)
                            .allowsHitTesting(false)
                    } else if let file, active {
                        MoviePreview(store: store, mediaID: video.id, url: file, audible: sound && hovered,
                                     hoverPosition: scrubOnHover ? hoverPosition : nil).id(file)
                    }
                }
                .overlay(alignment: .top) {
                    if let captureStatus {
                        Text(verbatim: captureStatus).font(.caption).padding(6)
                            .background(.regularMaterial, in: Capsule())
                            .padding(6).allowsHitTesting(false)
                    }
                    if hovered, active, let hoverX, width > 0, animation != nil || file != nil {
                        Button("Save Frame") {
                            capture(video, at: scrubOnHover ? hoverPosition ?? hoverX / width : hoverX / width)
                        }
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                        .frame(width: 0, height: 0).clipped().allowsHitTesting(false).accessibilityHidden(true)
                        .disabled(savingFrame || store.isBusy)
                    }
                }
                .task(id: captureStatus) {
                    guard captureStatus != nil else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    captureStatus = nil
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
                .onContinuousHover { hover in
                    switch hover {
                    case .active(let point):
                        hovered = true
                        if scrubOnHover, let last = hoverX, abs(last - point.x) >= 3, width > 0 {
                            hoverPosition = max(0, min(1, point.x / width))
                            hoverX = point.x
                        } else if hoverX == nil {
                            hoverX = point.x
                        }
                    case .ended:
                        hovered = false
                        hoverX = nil
                        hoverPosition = nil
                    }
                }
                .task(id: active ? video.sha256 : nil) {
                    file = nil
                    animation = nil
                    guard active else { return }
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    if video.kind == .image {
                        guard let data = try? await store.loadDecryptedMediaBytes(for: video),
                              !Task.isCancelled, store.isUnlocked else { return }
                        animation = data
                        return
                    }
                    guard let url = await store.decryptedMediaTempURL(for: video),
                          !Task.isCancelled, store.isUnlocked else { return }
                    file = url
                }
                .onDisappear {
                    hovered = false
                    hoverX = nil
                    hoverPosition = nil
                    file = nil
                    animation = nil
                }
        } else {
            content
        }
    }
    private func capture(_ video: ArchivedMedia, at position: CGFloat) {
        guard !savingFrame, !store.isBusy else { return }
        savingFrame = true
        Task {
            defer { savingFrame = false }
            do {
                try await store.saveHoveredFrame(video, position: position, from: pinID)
                captureStatus = AppLanguage.text("Frame saved")
            } catch {
                captureStatus = store.lastError ?? AppLanguage.text("Unable to save frame")
            }
        }
    }

}

private struct VideoPlayerContainer: NSViewRepresentable {
    let url: URL
    let showControls: Bool
    let isMuted: Bool
    let displayMode: MediaDisplayMode

    final class Coordinator {
        var queuePlayer: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var standardPlayer: AVPlayer?
        var currentURL: URL?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        if showControls {
            let view = AVPlayerView()
            view.controlsStyle = .inline
            view.showsFrameSteppingButtons = true
            let player = AVPlayer(url: url)
            player.isMuted = false
            view.player = player
            context.coordinator.standardPlayer = player
            context.coordinator.currentURL = url
            return view
        } else {
            let hostView = LoopingLayerView(frame: .zero)
            configureLoopingPlayer(on: hostView, coordinator: context.coordinator)
            return hostView
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if showControls, let playerView = nsView as? AVPlayerView {
            if context.coordinator.currentURL != url {
                context.coordinator.standardPlayer?.pause()
                let player = AVPlayer(url: url)
                playerView.player = player
                context.coordinator.standardPlayer = player
                context.coordinator.currentURL = url
            }
        } else if let hostView = nsView as? LoopingLayerView {
            if context.coordinator.currentURL != url {
                configureLoopingPlayer(on: hostView, coordinator: context.coordinator)
            }
            context.coordinator.queuePlayer?.isMuted = isMuted
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.queuePlayer?.pause()
        coordinator.looper?.disableLooping()
        coordinator.queuePlayer?.removeAllItems()
        coordinator.looper = nil
        coordinator.queuePlayer = nil
        coordinator.standardPlayer?.pause()
        coordinator.standardPlayer = nil
    }

    private func configureLoopingPlayer(on hostView: LoopingLayerView, coordinator: Coordinator) {
        coordinator.queuePlayer?.pause()
        coordinator.looper?.disableLooping()
        let item = AVPlayerItem(url: url)
        let queuePlayer = AVQueuePlayer()
        queuePlayer.isMuted = isMuted
        let looper = AVPlayerLooper(player: queuePlayer, templateItem: item)
        hostView.playerLayer.player = queuePlayer
        hostView.playerLayer.videoGravity = displayMode == .fill ? .resizeAspectFill : .resizeAspect
        coordinator.queuePlayer = queuePlayer
        coordinator.looper = looper
        coordinator.currentURL = url
        queuePlayer.play()
    }
}

private final class LoopingLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}
