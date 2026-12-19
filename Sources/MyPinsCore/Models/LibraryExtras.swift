// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import CoreImage
import AVKit
import UniformTypeIdentifiers

struct ColorChip: Equatable, Identifiable {
    var id: String { hex }
    let hex: String
    let red, green, blue: Double
    init?(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let n = Int(digits, radix: 16) else { return nil }
        hex = digits.uppercased()
        red = Double((n >> 16) & 255) / 255
        green = Double((n >> 8) & 255) / 255
        blue = Double(n & 255) / 255
    }
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var cssRGB: String {
        let values = [red, green, blue].map { String(Int(($0 * 255).rounded())) }
        return "rgb(" + values.joined(separator: ", ") + ")"
    }

    var cssHSL: String {
        let high = max(red, green, blue), low = min(red, green, blue)
        let delta = high - low
        let lightness = (high + low) / 2
        let saturation = delta == 0 ? 0 : delta / (1 - abs(2 * lightness - 1))
        var sector = 0.0
        if delta > 0 {
            if high == red { sector = (green - blue) / delta }
            else if high == green { sector = 2 + (blue - red) / delta }
            else { sector = 4 + (red - green) / delta }
        }
        let degrees = (Int((sector * 60).rounded()) + 360) % 360
        return "hsl(\(degrees), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
    }

    func png() throws -> Data {
        let fill = CIColor(red: red, green: green, blue: blue)
        let image = CIImage(color: fill).cropped(to: CGRect(x: 0, y: 0, width: 512, height: 512))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = CIContext().pngRepresentation(of: image, format: .RGBA8, colorSpace: space)
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}

struct ColorComposer: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var value: String
    init(store: ClipStore, initialHex: String = "5484EA") {
        self.store = store
        _value = State(initialValue: "#" + initialHex)
    }

    private var visibleColors: [String] {
        Array(Set(store.clips.filter { $0.trashedAt == nil }.flatMap { $0.visual?.colors ?? [] }))
            .compactMap { ColorChip($0)?.hex }
    }
    @State private var saving = false
    @State private var failure = ""
    private var chip: ColorChip? { ColorChip(value) }
    var body: some View {
        VStack(spacing: 18) {
            RoundedRectangle(cornerRadius: 20).fill(chip?.color ?? .clear)
                .frame(height: 156).overlay { if chip == nil { Text("Enter six hex digits") } }
            HStack {
                TextField("Hex color", text: $value).font(.title3.monospaced())
                ColorPicker("Pick", selection: Binding(get: { chip?.color ?? .gray }, set: { color in
                    let c = color.resolve(in: EnvironmentValues())
                    let values = [c.red,c.green,c.blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
                    value = String(format: "#%02X%02X%02X", values[0], values[1], values[2])
                }), supportsOpacity: false)
            }
            let colors = visibleColors
            if !colors.isEmpty {
                Button("Sample Visible Pins", systemImage: "dice") {
                    let other = colors.filter { $0 != chip?.hex }
                    if let hex = other.randomElement() ?? colors.first { value = "#" + hex }
                }
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Find Similar") {
                    guard let chip else { return }
                    store.searchQuery = "color:" + chip.hex
                    Task { try? await store.reloadSearchResults() }
                    dismiss()
                }.disabled(chip == nil)
                Button("Save Color") {
                    guard let chip else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            let file = PinAttachment(data: try chip.png(), mimeType: "image/png", filename: "#" + chip.hex + ".png")
                            guard let pin = await store.savePost(rawURL: Clip.clipboardFileURL, tags: ["color"],
                                folder: store.selectedFolder, attachedFile: file) else {
                                failure = store.lastError ?? "Try saving again."; return
                            }
                            await store.editClip(id: pin.id) {
                                $0.title = "#" + chip.hex
                                $0.visual = VisualInfo(text: "", labels: ["color"], colors: [chip.hex], width: 512, height: 512)
                            }
                            dismiss()
                        } catch { failure = error.localizedDescription }
                    }
                }.disabled(chip == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(20).disabled(saving)
        #if os(macOS)
        .frame(width: 400)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

struct LinkBatch: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var status = ""
    @State private var running = false
    @State private var stopping = false

    static func links(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: \.isWhitespace).compactMap { token in
            guard let url = URL(string: String(token)), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  seen.insert(url.absoluteString).inserted else { return nil }
            return url.absoluteString
        }
    }
    var body: some View {
        let links = Self.links(input)
        NavigationStack {
            VStack(alignment: .leading) {
                Text("Paste one web address per line. Duplicate addresses in this list are skipped.").font(.callout)
                TextEditor(text: $input).font(.body.monospaced()).disabled(running)
                Text(status.isEmpty ? "\(links.count) unique links" : status).font(.footnote)
            }.padding().navigationTitle("Import Links")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringKey(running ? "Stop" : "Done")) { if running { stopping = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import \(links.count)") { run(links) }.disabled(links.isEmpty || running)
                }
            }
        }.interactiveDismissDisabled(running)
        #if os(macOS)
        .frame(width: 510, height: 370)
        #endif
    }
    private func run(_ list: [String]) {
        running = true
        stopping = false
        let destination = store.selectedFolder
        let root = store.vaultStatus?.vaultURL
        Task {
            defer { running = false }
            var remaining = list
            var saved = 0
            for (index, link) in list.enumerated() {
                guard !stopping, store.isUnlocked, store.vaultStatus?.vaultURL == root else { break }
                status = "Importing \(index + 1) of \(list.count)"
                if await store.savePost(rawURL: link, folder: destination) != nil {
                    saved += 1
                    remaining.removeAll { $0 == link }
                }
            }
            input = remaining.joined(separator: "\n")
            status = "\(saved) saved · \(remaining.count) remaining"
        }
    }
}

struct SlideDeck: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var playing = true
    @State private var seconds = 5
    @State private var player: AVPlayer?
    @State private var image: CGImage?
    @State private var unavailable = false
    private var slides: [Clip] {
        store.clips.filter { $0.trashedAt == nil && $0.media.contains { [.video,.image].contains($0.kind) } }
    }
    var body: some View {
        let items = slides
        let pin = items.isEmpty ? nil : items[min(index, items.count - 1)]
        VStack(spacing: 12) {
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Text(pin?.displayTitle ?? "Slideshow").lineLimit(1)
                Spacer()
                Picker("Interval", selection: $seconds) {
                    ForEach([3,5,10,20,60], id: \.self) { Text("\($0)s").tag($0) }
                }.labelsHidden().fixedSize()
            }
            ZStack {
                Color.black
                if pin == nil { Text("No images or videos in this view") }
                else if let player { VideoPlayer(player: player) }
                else if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                else if unavailable { Text("Media unavailable") }
                else { ProgressView() }
            }.clipShape(.rect(cornerRadius: 12))
            HStack(spacing: 22) {
                Button("Previous", systemImage: "backward.fill") { step(-1, count: items.count) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button(LocalizedStringKey(playing ? "Pause" : "Play"), systemImage: playing ? "pause.fill" : "play.fill") {
                    playing.toggle()
                    if playing { player?.play() } else { player?.pause() }
                }.keyboardShortcut(.space, modifiers: [])
                Button("Next", systemImage: "forward.fill") { step(1, count: items.count) }.keyboardShortcut(.rightArrow, modifiers: [])
                Text("\(min(index + 1, items.count)) / \(items.count)").font(.caption.monospacedDigit())
            }.labelStyle(.iconOnly).disabled(items.isEmpty)
        }
        .padding().background(.black).preferredColorScheme(.dark)
        #if os(macOS)
        .frame(minWidth: 680, idealWidth: 960, minHeight: 480, idealHeight: 700)
        #endif
        .task(id: pin?.id) {
            player?.pause()
            player = nil
            image = nil
            unavailable = false
            guard let pin, let media = pin.media.first(where: { $0.kind == .video }) ?? pin.media.first(where: { $0.kind == .image }) else { return }
            if media.kind == .video, let url = await store.decryptedMediaTempURL(for: media), !Task.isCancelled {
                let movie = AVPlayer(url: url)
                player = movie
                if playing { movie.play() }
            } else if let data = try? await store.loadDecryptedMediaBytes(for: media) {
                let rendered = try? await ImageFraming().render(data, preview: true)
                if !Task.isCancelled { image = rendered; unavailable = rendered == nil }
            } else if !Task.isCancelled { unavailable = true }
        }
        .task(id: "\(index)-\(playing)-\(seconds)-\(image != nil || player != nil || unavailable)") {
            guard playing, items.count > 1, image != nil || player != nil || unavailable else { return }
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            if !Task.isCancelled { step(1, count: items.count) }
        }
        .onDisappear { player?.pause() }
    }
    private func step(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        index = (index + delta + count) % count
    }
}
