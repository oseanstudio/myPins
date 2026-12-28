// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import PDFKit
import AVKit

extension ArchivedMedia {
    public var isPDF: Bool {
        mimeType.split(separator: ";").first?.lowercased() == "application/pdf" ||
            filename?.lowercased().hasSuffix(".pdf") == true
    }
    var previewTime: Double {
        guard let value = coverSeconds, value.isFinite, value >= 0 else { return 0 }
        return value
    }
    var thumbnailID: String {
        guard kind == .video, coverSeconds != nil else { return sha256 }
        return sha256 + "-" + String(previewTime)
    }
}

#if os(macOS)
private struct DocumentSurface: NSViewRepresentable {
    let view: PDFView
    func makeNSView(context: Context) -> PDFView { view }
    func updateNSView(_ nsView: PDFView, context: Context) {}
}
#else
private struct DocumentSurface: UIViewRepresentable {
    let view: PDFView
    func makeUIView(context: Context) -> PDFView { view }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
#endif

public struct DocumentReader: View {
    let url: URL
    @State private var expanded = false
    public init(url: URL) { self.url = url }
    public var body: some View {
        Button("Read PDF", systemImage: "doc.richtext") { expanded = true }
        #if os(macOS)
        .sheet(isPresented: $expanded) { Reader(url: url).frame(minWidth: 620, minHeight: 580) }
        #else
        .fullScreenCover(isPresented: $expanded) { Reader(url: url) }
        #endif
    }
}

private struct Reader: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var view = PDFView()
    @State private var page = 0
    @State private var count = 0
    @State private var failed = false
    @State private var query = ""
    @State private var missing = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Previous Page", systemImage: "chevron.left") { view.goToPreviousPage(nil) }.disabled(page < 2)
                Text("\(page) / \(count)").monospacedDigit()
                Button("Next Page", systemImage: "chevron.right") { view.goToNextPage(nil) }.disabled(page >= count)
                Spacer()
                ShareLink(item: url)
            }.labelStyle(.iconOnly).padding(.horizontal)
            if failed {
                ContentUnavailableView("Cannot Display PDF", systemImage: "doc.badge.ellipsis",
                    description: Text("The document may be damaged or password protected."))
            } else {
                HStack {
                    TextField("Find in PDF", text: $query).textFieldStyle(.roundedBorder)
                        .onSubmit { find() }
                        .onChange(of: query) { _, _ in missing = false; view.clearSelection() }
                    if missing { Text("No match").font(.caption) }
                    Button("Find Next", systemImage: "magnifyingglass") { find() }
                        .labelStyle(.iconOnly).disabled(query.isEmpty)
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { view.zoomOut(nil) }.labelStyle(.iconOnly)
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { view.zoomIn(nil) }.labelStyle(.iconOnly)
                }.padding(.horizontal)
                DocumentSurface(view: view).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.vertical)
        .onAppear {
            guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else {
                failed = true
                return
            }
            count = document.pageCount
            page = 1
            view.displayMode = .singlePageContinuous
            view.displayDirection = .vertical
            view.document = document
            view.autoScales = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: view)) { _ in
            guard let current = view.currentPage, let doc = view.document else { return }
            let index = doc.index(for: current)
            if index < count { page = index + 1 }
        }
    }

    private func find() {
        guard !query.isEmpty, let doc = view.document else { return }
        let next = doc.findString(query, fromSelection: view.currentSelection, withOptions: .caseInsensitive)
            ?? doc.findString(query, fromSelection: nil, withOptions: .caseInsensitive)
        missing = next == nil
        if let next {
            view.setCurrentSelection(next, animate: true)
            view.go(to: next)
        }
    }
}

public struct PinPlayer: View {
    @ObservedObject var store: ClipStore
    let pinID: UUID
    let media: ArchivedMedia
    let url: URL
    @State private var player: AVPlayer
    private let showsTools: Bool
    private let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2]
    @State private var speed: Float = 1
    @State private var muted = false
    @State private var savingFrame = false
    #if os(macOS)
    @AppStorage("hideIdleVideoTools") private var hideIdleTools = false
    @State private var lastPointerMotion = Date()
    @State private var controlsHidden = false
    @FocusState private var playerFocused: Bool
    #endif

    private var hidesTools: Bool {
        #if os(macOS)
        hideIdleTools && controlsHidden && media.kind == .video && !playerFocused
        #else
        false
        #endif
    }
    @State private var status = ""

    public init(store: ClipStore, pinID: UUID, media: ArchivedMedia, url: URL, showsTools: Bool = true) {
        self.showsTools = showsTools
        self.store = store
        self.pinID = pinID
        self.media = media
        self.url = url
        _player = State(initialValue: AVPlayer(url: url))
    }

    private var playbackTools: some View {
        HStack {
            if media.kind == .video {
                FrameControls(player)
                Button {
                    muted = !player.isMuted
                    player.isMuted = muted
                } label: {
                    Image(systemName: muted ? "speaker.slash" : "speaker.wave.2")
                }
                .accessibilityLabel(LocalizedStringKey(muted ? "Unmute" : "Mute"))
                #if os(macOS)
                .keyboardShortcut("m", modifiers: [])
                #endif
                Menu("Cover", systemImage: "photo") {
                    Button("Use Current Frame") {
                        player.pause()
                        let time = player.currentTime().seconds
                        if time.isFinite && time >= 0 { updateCover(time) }
                    }
                    Button("Reset Cover") { updateCover(nil) }
                    Divider()
                    Button("Save Frame") { saveStill() }.disabled(savingFrame || store.isBusy)
                }.fixedSize()
            }
            Spacer()
            Menu {
                ForEach(speeds, id: \.self) { value in
                    Button(value.formatted() + "×") {
                        setSpeed(value)
                    }
                }
            } label: { Text(speed.formatted() + "×") }
            .fixedSize().accessibilityLabel("Playback speed")
        }.controlSize(.small)
    }

    public var body: some View {
        VStack {
            VideoPlayer(player: player).frame(height: media.kind == .audio ? 88 : 260)
            if showsTools {
                VStack {
                    if media.kind == .video { MovieTimeline(player) }
                    playbackTools
                }
                .opacity(hidesTools ? 0 : 1)
                .allowsHitTesting(!hidesTools)
                .accessibilityHidden(hidesTools)
            }
            if !status.isEmpty { Text(status).font(.caption) }
        }
        #if os(macOS)
        .onContinuousHover { phase in
            if case .active = phase, hideIdleTools && media.kind == .video {
                controlsHidden = false
                lastPointerMotion = Date()
            }
        }
        .task(id: hideIdleTools && media.kind == .video ? lastPointerMotion : nil) {
            guard hideIdleTools, media.kind == .video else { controlsHidden = false; return }
            do {
                try await Task.sleep(for: .seconds(3))
                controlsHidden = true
            } catch is CancellationError {
                return
            } catch {}
        }
        #endif
        .focusable()
        #if os(macOS)
        .focused($playerFocused)
        .onKeyPress("s", phases: .down) { key in
            guard key.modifiers == [.command, .shift], media.kind == .video,
                  !savingFrame, !store.isBusy else { return .ignored }
            saveStill()
            return .handled
        }
        #endif
        .onKeyPress(phases: [.down, .repeat]) { key in
            guard media.kind == .video, key.modifiers.intersection([.command, .control, .option]).isEmpty,
                  let index = speeds.firstIndex(of: speed) else { return .ignored }
            let step: Int
            switch key.characters {
            case ",", "<": step = -1
            case ".", ">": step = 1
            default: return .ignored
            }
            if key.modifiers.contains(.shift) || key.characters == "<" || key.characters == ">" {
                setSpeed(speeds[max(0, min(speeds.count - 1, index + step))])
            } else {
                player.pause()
                player.currentItem?.step(byCount: step)
            }
            return .handled
        }
        .onAppear {
            guard media.kind == .video, store.isUnlocked,
                  let resume = store.previewPlayback.take(media.id) else { return }
            muted = resume.muted
            player.isMuted = muted
            player.seek(to: CMTime(seconds: resume.seconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            if resume.playing { player.play() }
        }
        .onDisappear {
            player.pause()
            if store.isUnlocked { store.previewPlayback.restore(media.id) }
        }
    }

    private func setSpeed(_ value: Float) {
        speed = value
        player.defaultRate = value
        if player.rate > 0 { player.rate = value }
    }

    private func saveStill() {
        let time = player.currentTime()
        guard time.isNumeric, time.seconds >= 0, let vault = store.vaultStatus?.vaultURL else { return }
        savingFrame = true
        Task {
            defer { savingFrame = false }
            do {
                let data = try await MovieStill.png(url: url, at: time)
                guard store.isUnlocked, store.vaultStatus?.vaultURL == vault else { return }
                let frame = PinAttachment(data: data, mimeType: "image/png", filename: "Frame.png")
                if await store.saveMediaStill(frame, from: pinID, in: vault) != nil {
                    status = AppLanguage.text("Frame saved")
                } else {
                    status = store.lastError ?? AppLanguage.text("Unable to save frame")
                }
            } catch { status = error.localizedDescription }
        }
    }

    private func updateCover(_ time: Double?) {
        let target = media.id
        Task {
            await store.editClip(id: pinID) { pin in
                guard pin.media.contains(where: { $0.id == target }) else { return }
                for index in pin.media.indices where pin.media[index].kind == .video {
                    pin.media[index].coverSeconds = pin.media[index].id == target ? time : nil
                }
            }
            status = store.lastError ?? (time == nil ? "Cover reset" : "Cover updated")
        }
    }
}
