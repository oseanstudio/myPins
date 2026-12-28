// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import ImageIO
#if os(macOS)
import AppKit
#endif

/// Keep a single decoded frame in the view instead of retaining a full animation.
public actor GIFFrames {
    private let source: CGImageSource
    private let count: Int
    private var index = 0

    public init?(_ bytes: Data) {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetCount(source) > 1 else { return nil }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    public func next() -> (image: CGImage, delay: Double, index: Int)? {
        let options = [kCGImageSourceShouldCache: false,
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options) else { return nil }
        let metadata = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString:Any]
        let gif = metadata?[kCGImagePropertyGIFDictionary] as? [CFString:Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        let displayed = index
        index = (index + 1) % count
        return (image, delay.isFinite && delay >= 0.02 ? min(delay, 3600) : 0.1, displayed)
    }

    func originalFrame(at position: CGFloat) throws -> CGImage {
        guard position.isFinite else { throw CocoaError(.fileReadCorruptFile) }
        let index = min(count - 1, Int(max(0, min(1, position)) * CGFloat(count)))
        return try originalFrame(at: index)
    }

    func originalFrame(at index: Int) throws -> CGImage {
        guard (0..<count).contains(index),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = metadata[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              width * height <= 32_000_000,
              let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }
}

enum PictureMode: String, CaseIterable {
    case auto = "Auto", fit = "Fit", fill = "Fill", original = "100%"

    func size(pixels: CGSize, in viewport: CGSize, scale: CGFloat, zoom: CGFloat) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let w = viewport.width / pixels.width, h = viewport.height / pixels.height
        let actual = 1 / max(1, scale)
        let ratio: CGFloat
        switch self {
        case .auto: ratio = min(actual, w, h)
        case .fit: ratio = min(w, h)
        case .fill: ratio = max(w, h)
        case .original: ratio = actual
        }
        return CGSize(width: pixels.width * ratio * zoom, height: pixels.height * ratio * zoom)
    }

    static func bounded(_ offset: CGSize, image: CGSize, viewport: CGSize) -> CGSize {
        func clamp(_ value: CGFloat, _ span: CGFloat) -> CGFloat {
            let limit = max(0, span / 2)
            return min(limit, max(-limit, value))
        }
        return CGSize(width: clamp(offset.width, image.width - viewport.width),
                      height: clamp(offset.height, image.height - viewport.height))
    }
}

private struct PictureRaster: Sendable {
    let image: CGImage
    let pixels: CGSize

    static func decode(_ bytes: Data, develop: Bool) async throws -> Self {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String:Any],
              let w = props["PixelWidth"] as? Int, let h = props["PixelHeight"] as? Int, w > 0, h > 0,
              let image = PhotoRaster.render(source, bytes: bytes,
                size: min(6144, max(1, Int(3500 * sqrt(Double(max(w,h)) / Double(min(w,h)))))), develop: develop) else { throw CocoaError(.fileReadCorruptFile) }
        let swap = (props["Orientation"] as? Int ?? 1) >= 5
        return Self(image: image, pixels: CGSize(width: swap ? h : w, height: swap ? w : h))
    }
}

private struct ExpandedPicture: View {
    @ObservedObject var store: ClipStore
    let items: [ArchivedMedia]
    let pinID: UUID
    @State var current: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    @AppStorage("rawDevelop") private var develop = false
    @AppStorage("pictureOpenMode") private var openMode = PictureMode.fit
    @State private var mode: PictureMode = .fit
    @State private var zoom: CGFloat = 1
    @State private var pan = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    @State private var raster: PictureRaster?
    @State private var frames: GIFFrames?
    @State private var frameIndex = 0
    @State private var savingFrame = false
    @State private var frameStatus: String?
    #if os(macOS)
    @State private var vector: NSImage?
    #endif
    @State private var unavailable = false
    @State private var attempt = 0

    var index: Int { items.firstIndex(where: { $0.id == current }) ?? 0 }
    func reset(_ value: PictureMode) { mode = value; zoom = 1; pan = .zero }
    func step(_ delta: Int) {
        guard !items.isEmpty else { return }
        current = items[(index + delta + items.count) % items.count].id
        reset(mode)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).keyboardShortcut(.cancelAction).frame(width: 44, height: 44)
                Spacer()
                if items.count > 1 {
                    Button("Previous", systemImage: "chevron.left") { step(-1) }
                        .labelStyle(.iconOnly).keyboardShortcut(.leftArrow, modifiers: [])
                    Text(verbatim: "\(index + 1) / \(items.count)").monospacedDigit()
                    Button("Next", systemImage: "chevron.right") { step(1) }
                        .labelStyle(.iconOnly).keyboardShortcut(.rightArrow, modifiers: [])
                }
                Spacer()
                if frames != nil {
                    Button("Save Frame", systemImage: "camera") { saveFrame() }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                        .disabled(raster == nil || savingFrame || store.isBusy)
                        .frame(minWidth: 44, minHeight: 44)
                }
                Button {
                    let modes = PictureMode.allCases
                    reset(modes[((modes.firstIndex(of: mode) ?? 0) + 1) % modes.count])
                } label: {
                    if zoom == 1 { Text(verbatim: mode == .original ? mode.rawValue : AppLanguage.text(mode.rawValue)) }
                    else { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                }
                .frame(minWidth: 58, minHeight: 44)
                .contextMenu {
                    ForEach(PictureMode.allCases, id: \.self) { value in
                        Button(value == .original ? value.rawValue : AppLanguage.text(value.rawValue)) { reset(value) }
                    }
                }
            }
            .padding(.horizontal, 12).buttonStyle(.borderless)
            if let frameStatus { Text(verbatim: frameStatus).font(.caption).padding(.bottom, 6) }
            GeometryReader { proxy in
                ZStack {
                    Color.black
                    if store.isUnlocked {
                        if let display {
                            picture(display.image, pixels: display.pixels, in: proxy.size)
                        } else if unavailable {
                            Button("Retry Attachment") { attempt += 1 }
                        } else { ProgressView() }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            }
        }
        #if os(macOS)
        .frame(minWidth: 340, idealWidth: 860, minHeight: 340, idealHeight: 620)
        #endif
        .preferredColorScheme(.dark).background(Color.black)
        .focusable().focused($focused).onAppear { reset(openMode); focused = true }
        .onKeyPress("r") {
            guard items.count > 1 else { return .ignored }
            step(Int.random(in: 1..<items.count))
            return .handled
        }
        .onKeyPress("z") { reset(mode == .original ? .fit : .original); return .handled }
        .onKeyPress("f") { reset(mode == .fill ? .fit : .fill); return .handled }
        .task(id: current.uuidString + String(attempt) + String(develop)) {
            clearImage()
            frameStatus = nil
            unavailable = false
            guard store.isUnlocked, let vault = store.vaultStatus?.vaultURL,
                  let item = items.first(where: { $0.id == current }) else { dismiss(); return }
            do {
                let bytes = try await store.loadDecryptedMediaBytes(for: item)
                try Task.checkCancellation()
                guard store.isUnlocked, store.vaultStatus?.vaultURL == vault else { return }
                #if os(macOS)
                if item.isSVG {
                    guard bytes.count <= 16 * 1024 * 1024, let image = NSImage(data: bytes),
                          image.size.width.isFinite, image.size.height.isFinite,
                          image.size.width > 0, image.size.height > 0 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    vector = image
                    return
                }
                #endif
                let result = try await PictureRaster.decode(bytes, develop: develop)
                if !Task.isCancelled, store.isUnlocked, store.vaultStatus?.vaultURL == vault {
                    raster = result
                    if item.mimeType.lowercased() == "image/gif" { frames = GIFFrames(bytes) }
                }
            } catch { if !Task.isCancelled { unavailable = true } }
        }
        .task(id: frames != nil && phase == .active && !reduceMotion ? current : nil) {
            guard let frames, let pixels = raster?.pixels, phase == .active, !reduceMotion else { return }
            while !Task.isCancelled, store.isUnlocked, let (image, delay, index) = await frames.next() {
                guard !Task.isCancelled, store.isUnlocked else { return }
                frameIndex = index
                raster = PictureRaster(image: image, pixels: pixels)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
        .onChange(of: store.isUnlocked) { _, active in if !active { clearImage(); dismiss() } }
        .onChange(of: store.vaultStatus?.vaultURL) { _, _ in clearImage(); dismiss() }
    }

    private var display: (image: Image, pixels: CGSize)? {
        #if os(macOS)
        if let vector {
            return (Image(nsImage: vector), CGSize(width: vector.size.width * scale, height: vector.size.height * scale))
        }
        #endif
        return raster.map { (Image(decorative: $0.image, scale: 1), $0.pixels) }
    }

    private func clearImage() {
        frames = nil
        frameIndex = 0
        raster = nil
        #if os(macOS)
        vector = nil
        #endif
    }

    private func saveFrame() {
        guard let frames, let root = store.vaultStatus?.vaultURL, !savingFrame else { return }
        savingFrame = true
        let selectedFrame = frameIndex
        let attachmentID = current
        Task {
            defer { savingFrame = false }
            do {
                let image = try await frames.originalFrame(at: selectedFrame)
                let data = try await Task.detached(priority: .userInitiated) { try MovieStill.png(image) }.value
                guard store.isUnlocked, store.vaultStatus?.vaultURL == root else { return }
                let frame = PinAttachment(data: data, mimeType: "image/png", filename: "Frame.png")
                let pin = await store.saveMediaStill(frame, from: pinID, in: root)
                if current == attachmentID {
                    frameStatus = pin == nil ? store.lastError ?? AppLanguage.text("Unable to save frame") : AppLanguage.text("Frame saved")
                }
            } catch {
                if current == attachmentID { frameStatus = error.localizedDescription }
            }
        }
    }

    private func picture(_ image: Image, pixels: CGSize, in viewport: CGSize) -> some View {
        func size(_ factor: CGFloat) -> CGSize {
            mode.size(pixels: pixels, in: viewport, scale: scale, zoom: factor)
        }
        func position(_ shift: CGSize, _ image: CGSize) -> CGSize {
            PictureMode.bounded(CGSize(width: pan.width + shift.width, height: pan.height + shift.height),
                                image: image, viewport: viewport)
        }
        let frame = size(min(12, max(0.25, zoom * pinch)))
        return image.resizable()
            .frame(width: frame.width, height: frame.height)
            .offset(position(drag, frame))
            .frame(width: viewport.width, height: viewport.height).contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if zoom != 1 { reset(.fit) }
                else if frame.width <= viewport.width && frame.height <= viewport.height { zoom = 2 }
                else { reset(.fit) }
            }
            .gesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in
                    zoom = min(12, max(0.25, zoom * value.magnification))
                    pan = position(.zero, size(zoom))
                })
            .simultaneousGesture(DragGesture()
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    if items.count > 1, frame.width <= viewport.width + 1,
                       abs(value.translation.width) > max(50, abs(value.translation.height) * 1.5) {
                        step(value.translation.width > 0 ? -1 : 1)
                    } else { pan = position(value.translation, frame) }
                })
    }
}

public extension View {
    @ViewBuilder func expandedPictures(_ selection: Binding<ArchivedMedia?>, pin: Clip, store: ClipStore) -> some View {
        let items = pin.media.filter { $0.kind == .image }
        #if os(iOS)
        fullScreenCover(item: selection) { item in
            ExpandedPicture(store: store, items: items, pinID: pin.id, current: item.id)
        }
        #else
        sheet(item: selection) { item in
            ExpandedPicture(store: store, items: items, pinID: pin.id, current: item.id)
        }
        #endif
    }
}
