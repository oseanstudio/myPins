// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import MyPinsCore
import UniformTypeIdentifiers
import UIKit
import PhotosUI
import Combine
import ImageIO

/// Keep the preview in memory only. Do not fetch links or queue content until Save.
struct QuickPinShelf: View {
    @ObservedObject var library: MobileLibrary
    let folder: String?
    @Binding var canvas: Bool
    let search: () -> Void
    let compose: () -> Void
    @Environment(\.scenePhase) private var phase
    @AppStorage("automaticClipboardPreview", store: .standard) private var automaticPreview = true
    @AppStorage("lastClipboardPreviewAttempt", store: .standard) private var attempted = -1
    @State private var revision = -1
    @State private var dismissed = -1
    @State private var suggestion: Suggestion?
    @State private var busy = false
    @State private var saved = false
    @State private var failure: String?

    enum Suggestion {
        case link, image, text, file
        var title: LocalizedStringKey {
            switch self {
            case .link: "Pin Link"
            case .image: "Pin Image"
            case .text: "Pin Text"
            case .file: "Pin File"
            }
        }
        var icon: String {
            switch self {
            case .link: "link"
            case .image: "photo"
            case .text: "text.alignleft"
            case .file: "doc"
            }
        }
    }

    private struct ShelfSurface: ViewModifier {
        @ViewBuilder func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: Capsule())
            } else {
                content.background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.1), radius: 9, y: 3)
            }
        }
    }

    @State private var previewText: String?
    @State private var previewImage: UIImage?
    @State private var previewSource: NSItemProvider?

    private func refresh() {
        guard phase == .active else { return }
        let board = UIPasteboard.general
        let current = board.changeCount
        guard revision != current else { return }
        revision = current
        saved = false
        previewText = nil
        previewImage = nil
        previewSource = nil
        if board.contains(pasteboardTypes: [UTType.fileURL.identifier, UTType.movie.identifier]) {
            suggestion = .file
        } else if board.hasURLs { suggestion = .link }
        else if board.hasImages { suggestion = .image }
        else if board.hasStrings { suggestion = .text }
        else { suggestion = nil }
    }

    private func preview() async {
        let token = revision
        guard automaticPreview, token >= 0, token != dismissed, token != attempted,
              suggestion != nil, phase == .active, token == UIPasteboard.general.changeCount else { return }
        // Record even a declined or cancelled request before invoking the system prompt.
        attempted = token
        guard let item = UIPasteboard.general.itemProviders.first else { return }
        let types = item.registeredTypeIdentifiers.compactMap { UTType($0) }
        var title: String?
        var thumbnail: UIImage?
        var kind = suggestion
        if item.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await PinProvider.loadURL(from: item), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            kind = .link
            title = url.absoluteString
        } else if let type = types.first(where: { $0.conforms(to: .image) }) {
            kind = .image
            thumbnail = await Self.thumbnail(item, type)
        } else if item.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            title = await withCheckedContinuation { continuation in
                _ = item.loadObject(ofClass: NSString.self) { @Sendable value, _ in
                    let string = (value as? NSString).map { $0 as String }
                    continuation.resume(returning: string?.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            if let title, let scheme = URL(string: title)?.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                kind = .link
            } else { kind = .text }
        } else {
            title = item.suggestedName
        }
        guard automaticPreview, !Task.isCancelled, token == revision, token == UIPasteboard.general.changeCount,
              token != dismissed, (title?.isEmpty == false || thumbnail != nil) else { return }
        previewText = title.map { String($0.prefix(160)) }
        previewImage = thumbnail
        suggestion = kind
        previewSource = item
    }

    private static func thumbnail(_ item: NSItemProvider, _ type: UTType) async -> UIImage? {
        await withCheckedContinuation { continuation in
            _ = item.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable file, _ in
                guard let file, let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 160
                      ] as CFDictionary) else { continuation.resume(returning: nil); return }
                continuation.resume(returning: UIImage(cgImage: thumb))
            }
        }
    }

    private func save(_ providers: [NSItemProvider]) {
        guard !busy, !providers.isEmpty else { return }
        guard revision == UIPasteboard.general.changeCount else { refresh(); return }
        let token = revision
        saved = false
        busy = true
        Task {
            defer { busy = false }
            do {
                for provider in providers { try await library.paste(provider, folder: folder) }
                guard token == revision else { return }
                saved = true
                try? await Task.sleep(for: .seconds(1.2))
                if revision == token { dismissed = token; clearPreview() }
            } catch { failure = error.localizedDescription }
        }
    }

    private func clearPreview() {
        previewSource = nil
        previewText = nil
        previewImage = nil
    }

    @ViewBuilder private var capture: some View {
        if busy && !saved {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
        } else if saved && dismissed != revision {
            Label("Saved", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
        } else if let item = previewSource, let suggestion, dismissed != revision, phase == .active {
            Button { save([item]) } label: {
                HStack(spacing: 7) {
                    if let previewImage {
                        Image(uiImage: previewImage).resizable().scaledToFill().frame(width: 32, height: 32)
                            .clipShape(.rect(cornerRadius: 9)).privacySensitive()
                    } else {
                        Image(systemName: "pin.fill").font(.subheadline)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(suggestion.title).font(.subheadline.bold()).lineLimit(1)
                        if let previewText {
                            Text(verbatim: previewText).font(.caption).lineLimit(1)
                                .truncationMode(.middle).privacySensitive().foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44)
                .background(.tint.opacity(0.13), in: Capsule())
            }
            .foregroundStyle(.tint)
            .accessibilityHint(Text(verbatim: folder ?? AppLanguage.text("Inbox")))
            .accessibilityAction(named: Text("Close")) { dismissSuggestion() }
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded {
                if $0.translation.height > 28 { dismissSuggestion() }
            })
            .contextMenu { Button("Close", systemImage: "xmark") { dismissSuggestion() } }
        } else {
            ViewThatFits(in: .horizontal) {
                PasteButton(supportedContentTypes: [.url,.image,.plainText,.movie,.fileURL]) { save($0) }
                    .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).fixedSize()
                PasteButton(supportedContentTypes: [.url,.image,.plainText,.movie,.fileURL]) { save($0) }
                    .labelStyle(.iconOnly).buttonBorderShape(.circle)
            }.frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func dismissSuggestion() {
        dismissed = revision
        clearPreview()
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Button("Search", systemImage: "magnifyingglass", action: search)
                    .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
                Button {
                    canvas.toggle()
                } label: {
                    Label(LocalizedStringKey(canvas ? "Library" : "Canvas"),
                          systemImage: canvas ? "square.grid.2x2" : "rectangle.on.rectangle.angled")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.labelStyle(.iconOnly)
                capture
                LatestPhotoButton(library: library, folder: folder)
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
            .padding(.horizontal, 5).frame(minHeight: 56).modifier(ShelfSurface())
            Button(action: compose) {
                Image(systemName: "plus").font(.title2.weight(.semibold))
                    .frame(width: 54, height: 54).background(Color.accentColor, in: Circle())
                    .foregroundStyle(.white)
            }.accessibilityLabel("Add Pin")
        }
        .font(.title3.weight(.medium)).buttonStyle(.plain)
        .frame(maxWidth: 510).padding(.horizontal, 12).padding(.vertical, 6)
        .animation(.snappy, value: dismissed)
        .sensoryFeedback(.success, trigger: saved) { _, value in value }
        .task(id: revision) { await preview() }
        .onChange(of: automaticPreview) { _, enabled in
            if enabled {
                attempted = -1
                Task { await preview() }
            } else { clearPreview() }
        }
        .onChange(of: phase, initial: true) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification).receive(on: DispatchQueue.main)) { _ in refresh() }
        .alert("New Pin", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

struct PhotoCapture: UIViewControllerRepresentable {
    let pick: (NSItemProvider?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let pick: (NSItemProvider?) -> Void
        init(_ pick: @escaping (NSItemProvider?) -> Void) { self.pick = pick }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            pick(results.first?.itemProvider)
        }
    }
}
