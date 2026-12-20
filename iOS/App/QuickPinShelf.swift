// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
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
    @Environment(\.isSearching) private var searching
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

    var body: some View {
        VStack(spacing: 0) {
            if !canvas, let suggestion, dismissed != revision, !searching, phase == .active, let previewSource {
                HStack(spacing: 10) {
                    if let previewImage, !saved {
                        Image(uiImage: previewImage).resizable().scaledToFill().frame(width: 42, height: 42)
                            .clipShape(.rect(cornerRadius: 12)).accessibilityLabel(suggestion.title)
                    } else {
                        Image(systemName: saved ? "checkmark.circle.fill" : suggestion.icon)
                            .font(.body.weight(.semibold)).foregroundStyle(saved ? Color.green : Color.accentColor)
                            .frame(width: 26)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        if let previewText, !saved {
                            Text(verbatim: previewText).font(.subheadline.weight(.medium)).lineLimit(2).privacySensitive()
                        } else {
                            Text(saved ? "Saved" : suggestion.title).font(.subheadline.weight(.semibold))
                        }
                        if let folder { Text(verbatim: folder).font(.caption).foregroundStyle(.secondary) }
                        else { Text("Inbox").font(.caption).foregroundStyle(.secondary) }
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    if busy {
                        ProgressView().padding(.trailing)
                    } else if !saved {
                        Button("Save") { save([previewSource]) }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).fixedSize()
                        Button { dismissed = revision; clearPreview() } label: {
                            Image(systemName: "xmark").font(.footnote.bold()).foregroundStyle(.secondary)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Close")
                    }
                }
                .padding(.leading, 14).padding(.trailing, 2).padding(.vertical, 5)
                .frame(minHeight: 56)
                .modifier(ShelfSurface())
                .frame(maxWidth: 410).padding(.horizontal, 16).padding(.vertical, 6)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(spacing: 0) {
                Button(action: search) {
                    Label("Search", systemImage: "magnifyingglass")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                Button { canvas.toggle() } label: {
                    Label(LocalizedStringKey(canvas ? "Library" : "Canvas"),
                          systemImage: canvas ? "square.grid.2x2" : "rectangle.on.rectangle.angled")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                if canvas || previewSource == nil || dismissed == revision {
                    if busy { ProgressView().frame(width: 44, height: 44) }
                    else {
                        PasteButton(supportedContentTypes: [.url, .image, .plainText, .movie, .fileURL]) { save($0) }
                            .buttonBorderShape(.circle).frame(width: 48, height: 44)
                    }
                    Spacer(minLength: 0)
                }
                LatestPhotoButton(library: library, folder: folder)
                    .frame(width: 44, height: 44)
                Spacer(minLength: 0)
                MobileAddPin(library: library, folder: folder, compose: compose)
                    .frame(width: 44, height: 44).background(Color.accentColor, in: Circle())
                    .foregroundStyle(.white)
            }
            .font(.title3.weight(.medium)).labelStyle(.iconOnly).buttonStyle(.plain)
            .padding(.leading, 12).padding(.trailing, 6).frame(height: 56)
            .modifier(ShelfSurface())
            .frame(maxWidth: 410).padding(.horizontal, 16).padding(.vertical, 6)
        }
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

struct MobileAddPin: View {
    @ObservedObject var library: MobileLibrary
    let folder: String?
    let compose: () -> Void
    @State private var photos = false
    @State private var files = false
    @State private var busy = false
    @State private var saved = false
    @State private var failure: String?

    var body: some View {
        Menu {
            Button("Link or note", systemImage: "square.and.pencil", action: compose)
            Button("Photos", systemImage: "photo.on.rectangle") { photos = true }
            Button("Files", systemImage: "folder") { files = true }
        } label: {
            if busy { ProgressView() }
            else { Label("Add Pin", systemImage: saved ? "checkmark" : "plus").frame(width: 44, height: 44).contentShape(Circle()) }
        } primaryAction: { compose() }
        .disabled(busy)
        .sensoryFeedback(.success, trigger: saved) { _, value in value }
        .sheet(isPresented: $photos) {
            PhotoCapture { item in
                photos = false
                if let item { capture { try await library.paste(item, folder: folder) } }
            }.ignoresSafeArea()
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.data]) { result in
            capture { try await library.importFile(result.get(), folder: folder) }
        }
        .alert("Add Pin", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func capture(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await operation()
                busy = false
                saved = true
                try? await Task.sleep(for: .seconds(1))
                saved = false
            } catch {
                failure = error.localizedDescription
                busy = false
            }
        }
    }
}
