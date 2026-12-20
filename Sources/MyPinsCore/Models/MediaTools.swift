// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import AVKit
import CoreImage
import UniformTypeIdentifiers

struct ImageFraming: Equatable, Sendable {
    var turns = 0
    var zoom = 1.0
    var x = 0.5
    var y = 0.5
    var ratio = 0.0

    func render(_ data: Data, preview: Bool) async throws -> CGImage {
        guard var image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        image = image.oriented([.up,.right,.down,.left][((turns % 4) + 4) % 4])
        let rect = image.extent
        guard rect.width > 0, rect.height > 0, rect.width * rect.height <= 100_000_000 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let aspect = ratio == 0 ? rect.width / rect.height : CGFloat(ratio)
        let width = min(rect.width, rect.height * aspect) / zoom
        let height = width / aspect
        let crop = CGRect(x: rect.minX + (rect.width-width)*x, y: rect.minY + (rect.height-height)*(1-y),
                          width: width, height: height).integral.intersection(rect)
        image = image.cropped(to: crop)
        if preview {
            let scale = min(1.0, 960 / max(crop.width,crop.height))
            image = image.transformed(by: .init(scaleX: scale, y: scale))
        }
        guard let output = Self.context.createCGImage(image, from: image.extent) else { throw CocoaError(.fileReadCorruptFile) }
        return output
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    func png(_ data: Data) async throws -> Data {
        let image = try await render(data, preview: false)
        let result = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return result as Data
    }
}

extension Clip {
    var canRotateStills: Bool {
        !isArchived && trashedAt == nil && !media.isEmpty &&
        media.allSatisfy { $0.kind == .image && $0.mimeType.lowercased() != "image/gif" }
    }
}

public extension View {
    func rotationFailure(_ store: ClipStore) -> some View {
        alert("Crop & Rotate", isPresented: Binding(get: { store.rotationError != nil },
              set: { if !$0 { store.rotationError = nil } })) {
            Button("OK") { store.rotationError = nil }
        } message: { Text(store.rotationError ?? "") }
    }
}

public struct RotationActions: View {
    @ObservedObject var store: ClipStore
    let pins: [Clip]
    public init(store: ClipStore, pins: [Clip]) {
        self.store = store
        self.pins = pins
    }

    public var body: some View {
        if pins.contains(where: \.canRotateStills) {
            Group {
                Button("Rotate Left", systemImage: "rotate.left") { turn(false) }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Rotate Right", systemImage: "rotate.right") { turn(true) }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
            }.disabled(store.isBusy)
        }
    }

    private func turn(_ right: Bool) {
        Task {
            do { try await store.rotateStills(pins, clockwise: right) }
            catch { store.rotationError = error.localizedDescription }
        }
    }
}

public struct ImageTools: View {
    @ObservedObject var store: ClipStore
    let media: ArchivedMedia
    @State private var editing = false
    @State private var file: URL?
    let pinID: UUID
    public init(store: ClipStore, pinID: UUID, media: ArchivedMedia) {
        self.store = store; self.pinID = pinID; self.media = media
    }
    public var body: some View {
        HStack {
            Button("Crop & Rotate", systemImage: "crop.rotate") { editing = true }
            #if os(iOS)
            if let file { ShareLink(item: file) }
            #endif
        }.buttonStyle(.bordered).controlSize(.small)
        .sheet(isPresented: $editing) { ImageStudio(store: store, media: media, pinID: pinID) }
        #if os(iOS)
        .task(id: media.id) { file = await store.decryptedMediaTempURL(for: media) }
        #endif
    }
}

private struct ImageStudio: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: ClipStore
    let media: ArchivedMedia
    let pinID: UUID
    @State private var framing = ImageFraming()
    private func update(_ adjustment: ImageFraming?) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.adjustImage(pinID: pinID, media: media, framing: adjustment)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
    @State private var preview: CGImage?
    @State private var error = ""
    @State private var saving = false
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let pin = store.clips.first(where: { $0.id == pinID }), !pin.isArchived,
                   pin.trashedAt == nil, media.mimeType.lowercased() != "image/gif" {
                    if pin.imageOriginals?[media.id.uuidString] != nil {
                        Button("Revert") { update(nil) }
                    }
                    Button("Apply") { update(framing) }.disabled(preview == nil || framing == ImageFraming())
                }
                Button("Save Copy") {
                    saving = true
                    let edit = framing
                    Task {
                        defer { saving = false }
                        do {
                            let original = try await store.loadDecryptedMediaBytes(for: media)
                            let data = try await edit.png(original)
                            guard store.isUnlocked, await store.savePost(rawURL: Clip.clipboardFileURL, folder: store.selectedFolder,
                                attachedFile: PinAttachment(data: data, mimeType: "image/png", filename: "Crop.png")) != nil
                            else { error = store.lastError ?? "Unable to save copy."; return }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(preview == nil)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.black)
                if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFit() }
                else if error.isEmpty { ProgressView() }
            }.frame(minHeight: 120)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Left", systemImage: "rotate.left") { framing.turns -= 1 }.keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Right", systemImage: "rotate.right") { framing.turns += 1 }.keyboardShortcut(.rightArrow, modifiers: .command)
                Spacer()
                Button("Reset") { framing = ImageFraming() }.labelStyle(.titleOnly)
            }.labelStyle(.iconOnly)
            Picker("Crop", selection: $framing.ratio) {
                Text("Original").tag(0.0)
                Text("1:1").tag(1.0)
                Text("4:5").tag(0.8)
                Text("16:9").tag(16.0/9)
                Text("9:16").tag(9.0/16)
            }.pickerStyle(.segmented)
            Grid {
                GridRow { Image(systemName: "magnifyingglass"); Slider(value: $framing.zoom, in: 1...8).accessibilityLabel("Zoom") }
                GridRow { Image(systemName: "arrow.left.and.right"); Slider(value: $framing.x).accessibilityLabel("Horizontal position") }
                GridRow { Image(systemName: "arrow.up.and.down"); Slider(value: $framing.y).accessibilityLabel("Vertical position") }
            }
        }
        .disabled(saving).interactiveDismissDisabled(saving)
        .padding()
        #if os(macOS)
        .frame(width: 590, height: 650)
        #endif
        .task(id: framing) {
            do {
                try await Task.sleep(for: .milliseconds(50))
                let data = try await store.loadDecryptedMediaBytes(for: media)
                let next = try await framing.render(data, preview: true)
                try Task.checkCancellation()
                preview = next
                error = ""
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

public struct FrameControls: View {
    let player: AVPlayer
    public init(_ player: AVPlayer) { self.player = player }
    public var body: some View {
        HStack {
            Button("Previous Frame", systemImage: "backward.frame") {
                player.pause()
                player.currentItem?.step(byCount: -1)
            }
            Button("Next Frame", systemImage: "forward.frame") {
                player.pause()
                player.currentItem?.step(byCount: 1)
            }
        }.labelStyle(.iconOnly).buttonStyle(.bordered)
    }
}
