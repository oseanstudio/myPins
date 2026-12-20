// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import PhotosUI

/// Only inspect types and system pattern matches until the user taps the system Paste control.
struct QuickPinShelf: View {
    @ObservedObject var library: MobileLibrary
    let folder: String?
    @Environment(\.scenePhase) private var phase
    @Environment(\.isSearching) private var searching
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

    private func refresh() {
        guard phase == .active else { return }
        let board = UIPasteboard.general
        let current = board.changeCount
        guard revision != current else { return }
        revision = current
        saved = false
        if board.contains(pasteboardTypes: [UTType.fileURL.identifier, UTType.movie.identifier]) {
            suggestion = .file
        } else if board.hasURLs { suggestion = .link }
        else if board.hasImages { suggestion = .image }
        else if board.hasStrings {
            suggestion = .text
            board.detectPatterns(for: [\.probableWebURL]) { result in
                guard case .success(let matches) = result, !matches.isEmpty else { return }
                Task { @MainActor in
                    if revision == current { suggestion = .link }
                }
            }
        } else { suggestion = nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let suggestion, dismissed != revision, !searching {
                HStack(spacing: 10) {
                    Image(systemName: saved ? "checkmark.circle.fill" : suggestion.icon)
                        .font(.body.weight(.semibold)).foregroundStyle(saved ? Color.green : Color.accentColor)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(saved ? "Saved" : suggestion.title).font(.subheadline.weight(.semibold))
                        if let folder { Text(verbatim: folder).font(.caption).foregroundStyle(.secondary) }
                        else { Text("Inbox").font(.caption).foregroundStyle(.secondary) }
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    if busy {
                        ProgressView().padding(.trailing)
                    } else if !saved {
                        PasteButton(supportedContentTypes: [.url, .image, .plainText, .movie, .fileURL]) { providers in
                            guard !busy, !providers.isEmpty else { return }
                            let token = revision
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    for provider in providers { try await library.paste(provider, folder: folder) }
                                    guard token == revision else { return }
                                    saved = true
                                    try? await Task.sleep(for: .seconds(1.2))
                                    if revision == token { dismissed = token }
                                } catch { failure = error.localizedDescription }
                            }
                        }
                        .buttonBorderShape(.capsule)
                        .accessibilityHint(suggestion.title)
                        Button { dismissed = revision } label: {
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
        }
        .animation(.snappy, value: dismissed)
        .sensoryFeedback(.success, trigger: saved) { _, value in value }
        .onChange(of: phase, initial: true) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in refresh() }
        .alert("New Pin", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}

private struct PhotoCapture: UIViewControllerRepresentable {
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
            else { Label("Add Pin", systemImage: saved ? "checkmark" : "plus") }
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
