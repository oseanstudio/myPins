// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Vision
import ImageIO

extension VisualInfo {
    static func analyze(_ data: Data) async throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        let labels = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([text])
        try? handler.perform([labels])
        let words = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        let names = (labels.results ?? []).filter { $0.confidence >= 0.2 }.prefix(10).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        var buckets = [Int:Int]()
        if let ctx = CGContext(data: nil, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 192,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 48))
            for i in stride(from: 0, to: 48*48*4, by: 4) where bytes[i+3] > 200 {
                let r = Int(bytes[i] & 0xe0), g = Int(bytes[i+1] & 0xe0), b = Int(bytes[i+2] & 0xe0)
                buckets[(r << 16) + (g << 8) + b + 0x101010, default: 0] += 1
            }
        }
        let colors = buckets.sorted { $0.value > $1.value }.prefix(6).map { String(format: "%06X", $0.key) }
        return Self(text: words, labels: names, colors: colors, width: image.width, height: image.height)
    }
}

extension ClipStore {
    func analyzeImage(_ clip: Clip) async {
        guard let image = clip.media.first(where: { $0.kind == .image }) else { return }
        do {
            let data = try await loadDecryptedMediaBytes(for: image)
            let result = try await VisualInfo.analyze(data)
            guard !Task.isCancelled, isUnlocked else { return }
            await editClip(id: clip.id) { pin in
                if pin.media.contains(where: { $0.sha256 == image.sha256 }) { pin.visual = result }
            }
        } catch { lastError = error.localizedDescription }
    }
}

public struct PinInfo: View {
    @ObservedObject var store: ClipStore
    let original: Clip
    @State private var editing = false
    @State private var working = false
    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
    public init(_ clip: Clip, store: ClipStore) { original = clip; self.store = store }

    public var body: some View {
        let clip = store.clips.first { $0.id == original.id } ?? original
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Edit Pin", systemImage: "pencil") { editing = true }
                ShareLink(item: clip.reference) { Label("Share Reference", systemImage: "square.and.arrow.up") }
                    .labelStyle(.iconOnly)
                if working { ProgressView().controlSize(.small) }
                else if clip.media.contains(where: { $0.kind == .image }) {
                    Button("Analyze", systemImage: "text.viewfinder") {
                        working = true
                        Task { await store.analyzeImage(clip); working = false }
                    }
                }
            }.buttonStyle(.bordered).controlSize(.small)
            Menu("Copy", systemImage: "doc.on.doc") {
                Button("Item Link") { copy("mypins://item/" + clip.id.uuidString) }
                Button("Reference for Agent") { copy(clip.reference) }
                if let first = clip.media.first?.filename { Button("Filename") { copy(first) } }
                if let visual = clip.visual, !visual.text.isEmpty { Button("Recognized Text") { copy(visual.text) } }
            }.fixedSize()
            if let context = clip.context, !context.isEmpty { Text(context).textSelection(.enabled) }
            ForEach(clip.sourceLinks ?? [], id: \.self) { value in
                if let url = URL(string: value), ["http","https"].contains(url.scheme?.lowercased() ?? "") {
                    Link(value, destination: url).lineLimit(1)
                }
            }
            if let visual = clip.visual {
                HStack {
                    ForEach(visual.colors, id: \.self) { hex in
                        if let n = Int(hex, radix: 16) {
                            let fill = Color(red: Double(n >> 16 & 255)/255, green: Double(n >> 8 & 255)/255, blue: Double(n & 255)/255)
                            Menu {
                                Button("Copy #" + hex) { copy("#" + hex) }
                                ShareLink(item: "#" + hex) { Text("Share #" + hex) }
                                Button("Find Similar Colors") {
                                    store.searchQuery = "color:" + hex
                                    Task { try? await store.reloadSearchResults() }
                                }
                            } label: { Circle().fill(fill).frame(width: 24, height: 24) }
                            .accessibilityLabel("#" + hex)
                        }
                    }
                }
                Text(visual.labels.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                if !visual.text.isEmpty {
                    DisclosureGroup("Recognized Text") { Text(visual.text).textSelection(.enabled) }
                }
            }
        }.sheet(isPresented: $editing) { PinEditor(store: store, pins: [clip]) }
    }
}
