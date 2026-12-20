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
        let dimensions = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        var width = dimensions?[kCGImagePropertyPixelWidth as String] as? Int ?? image.width
        var height = dimensions?[kCGImagePropertyPixelHeight as String] as? Int ?? image.height
        if (dimensions?[kCGImagePropertyOrientation as String] as? Int ?? 1) >= 5 { swap(&width, &height) }
        let top = buckets.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(6)
        let colors = top.map { String(format: "%06X", $0.key) }
        let total = max(1, buckets.values.reduce(0, +))
        let coverage = top.map { Double($0.value) / Double(total) }
        return Self(text: words, labels: names, colors: colors, coverage: coverage, capturedAt: PinAttachment.photoDate(data), width: width, height: height)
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
    @State private var editingNote = false
    @State private var chosenColor: ColorChip?

    @ViewBuilder private func actions(_ chip: ColorChip) -> some View {
        Button("Find Similar Colors") {
            store.searchQuery = "color:" + chip.hex
            Task { try? await store.reloadSearchResults() }
        }
        Button("Save Color…") { chosenColor = chip }
        Divider()
        Button(AppLanguage.text("Copy #") + chip.hex) { copy("#" + chip.hex) }
        Button("Copy RGB") { copy(chip.cssRGB) }
        Button("Copy HSL") { copy(chip.cssHSL) }
        ShareLink(item: "#" + chip.hex) { Text(AppLanguage.text("Share #") + chip.hex) }
    }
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
            SnapshotButton(store: store, pins: [clip])
            Menu("Copy", systemImage: "doc.on.doc") {
                Button("Item Link") { copy("mypins://item/" + clip.id.uuidString) }
                Button("Reference for Agent") { copy(Clip.agentReferences([clip])) }
                if let first = clip.media.first?.filename { Button("Filename") { copy(first) } }
                if let visual = clip.visual, !visual.text.isEmpty { Button("Recognized Text") { copy(visual.text) } }
            }.fixedSize()
            if clip.url == Clip.clipboardTextURL, clip.trashedAt == nil {
                Button("Edit Note", systemImage: "square.and.pencil") { editingNote = true }
                    .sheet(isPresented: $editingNote) { NoteEditor(store: store, pin: clip) }
            }
            if let context = clip.context, !context.isEmpty { LinkedText(context) }
            ForEach(clip.sourceLinks ?? [], id: \.self) { value in
                if let url = URL(string: value), ["http","https"].contains(url.scheme?.lowercased() ?? "") {
                    Link(value, destination: url).lineLimit(1)
                }
            }
            if let visual = clip.visual {
                HStack {
                    ForEach(visual.colors, id: \.self) { hex in
                        if let chip = ColorChip(hex) {
                            Menu { actions(chip) } label: { Circle().fill(chip.color).frame(width: 24, height: 24) }
                                .contextMenu { actions(chip) }
                                .accessibilityLabel("#" + chip.hex)
                        }
                    }
                }
                Text(visual.labels.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                if !visual.text.isEmpty {
                    DisclosureGroup("Recognized Text") { Text(visual.text).textSelection(.enabled) }
                }
            }
        }.sheet(isPresented: $editing) { PinEditor(store: store, pins: [clip]) }
        .sheet(item: $chosenColor) { ColorComposer(store: store, initialHex: $0.hex) }
    }
}

// Rank the current results without opening originals or fetching cloud media.
enum VisualRank {
    private struct Features {
        let colors: [Int]
        let labels: Set<String>
        let aspect: Double
        init(_ info: VisualInfo) {
            colors = info.colors.prefix(6).compactMap { $0.count == 6 ? Int($0, radix: 16) : nil }
            labels = Set(info.labels)
            aspect = log(Double(max(1, info.width)) / Double(max(1, info.height)))
        }

        func score(_ other: Features) -> Double {
            var palette = 0.0
            var weight = 0.0
            for (index, color) in colors.enumerated() {
                var closest = 0.0
                for candidate in other.colors {
                    var distance = 0
                    for shift in [0, 8, 16] {
                        let delta = ((color >> shift) & 255) - ((candidate >> shift) & 255)
                        distance += delta * delta
                    }
                    closest = max(closest, 1 / (1 + Double(distance) / 6400))
                }
                let importance = 1 / Double(index + 1)
                palette += importance * closest
                weight += importance
            }
            let overlap = Double(labels.intersection(other.labels).count) / Double(max(1, labels.union(other.labels).count))
            return 0.5 * overlap + 0.4 * palette / max(weight, 1) + 0.1 / (1 + abs(aspect - other.aspect))
        }
    }

    static func ordered(_ pins: [Clip], around id: UUID) -> [Clip] {
        guard let base = pins.first(where: { $0.id == id })?.visual else { return pins }
        let seed = Features(base)
        let scores = pins.map { pin -> Double in
            if pin.id == id { return 2 }
            guard let info = pin.visual else { return -1 }
            return seed.score(Features(info))
        }
        return pins.indices.sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }.map { pins[$0] }
    }
}
