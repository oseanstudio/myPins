// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import CoreTransferable
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

enum PastedPinContent: Transferable {
    case link(String)
    case image(Data)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { data in
            Self.image(data)
        }
        ProxyRepresentation(importing: { (url: URL) in Self.link(url.absoluteString) })
        ProxyRepresentation(importing: { (text: String) in Self.link(text) })
    }
}

@MainActor
final class PinCaptureDraft: ObservableObject {
    @Published var url = "" {
        didSet {
            if url != oldValue { schedulePreview() }
        }
    }
    @Published var handle = ""
    @Published var tags = ""
    @Published var notes = ""
    @Published private(set) var pastedImageData: Data?
    @Published private(set) var pasteFeedback: String?
    @Published private(set) var isSaving = false
    @Published var attachPastedImage = false
    @Published var showOptions = false

    private let store: ClipStore
    private let basicClips: BasicClipsHandoff
    private var previewTask: Task<Void, Never>?

    init(store: ClipStore, basicClips: BasicClipsHandoff) {
        self.store = store
        self.basicClips = basicClips
    }

    var canSave: Bool {
        !isSaving && !store.isBusy && (!url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pastedImageData != nil)
    }

    func paste(_ items: [PastedPinContent]) {
        guard !isSaving, !store.isBusy else { return }
        pasteFeedback = nil
        for item in items {
            switch item {
            case .link(let text):
                guard let detected = PostExtractor.normalizeInputURL(text),
                      let host = detected.host, !host.isEmpty else { continue }
                if url != detected.absoluteString {
                    url = detected.absoluteString
                } else if store.activePreview == nil && !store.isPreviewLoading {
                    schedulePreview()
                }
                return
            case .image(let data):
                guard let image = NSBitmapImageRep(data: data),
                      let png = image.representation(using: .png, properties: [:]) else { continue }
                pastedImageData = png
                attachPastedImage = true
                return
            }
        }
        pasteFeedback = "Copy a web link or an image, then paste it here."
    }

    func removePastedImage() {
        pastedImageData = nil
        attachPastedImage = false
    }

    func clear() {
        if url.isEmpty {
            previewTask?.cancel()
            store.clearPreview()
        } else {
            url = ""
        }
        handle = ""
        tags = ""
        notes = ""
        removePastedImage()
        pasteFeedback = nil
    }

    func save() {
        guard canSave else { return }
        let rawURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = rawURL.isEmpty ? Clip.clipboardImageURL : rawURL
        let manualHandle = Clip.normalizeHandle(handle)
        let parsedTags = tags.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let capturedNotes = notes
        let image = (attachPastedImage || rawURL.isEmpty) ? pastedImageData : nil
        let originalLink = PostExtractor.normalizeInputURL(rawURL).flatMap { BasicClipsShortcut.webURL($0) }
        let needsLocalMetadata = manualHandle != nil || !parsedTags.isEmpty || !capturedNotes.isEmpty
        isSaving = true

        Task {
            defer { isSaving = false }
            var shortcutIssue: String?
            if !needsLocalMetadata, rawURL.isEmpty || originalLink != nil {
                do {
                    if try await basicClips.saveCapture(link: originalLink, image: image) {
                        clear()
                        pasteFeedback = "Saved in BasicClips."
                        return
                    }
                } catch {
                    shortcutIssue = error.localizedDescription
                }
            }
            if await store.savePost(
                rawURL: effectiveURL,
                manualHandle: manualHandle,
                tags: parsedTags,
                notes: capturedNotes,
                attachedImageData: image
            ) != nil {
                clear()
                if let shortcutIssue { pasteFeedback = "Saved in myPins. \(shortcutIssue)" }
            }
        }
    }

    private func schedulePreview() {
        previewTask?.cancel()
        store.clearPreview()
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PostExtractor.normalizeInputURL(trimmed) != nil else { return }
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled, !store.isBusy else { return }
            store.loadPreview(for: trimmed)
        }
    }
}
