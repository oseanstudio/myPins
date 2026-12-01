// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI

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
    @Published var attachClipboardImage = false
    @Published var showOptions = false

    private let store: ClipStore
    private let clipboard: ClipboardMonitor
    private var previewTask: Task<Void, Never>?

    init(store: ClipStore, clipboard: ClipboardMonitor) {
        self.store = store
        self.clipboard = clipboard
    }

    var canSave: Bool {
        !store.isBusy && (!url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || clipboard.hasImage)
    }

    func refreshClipboard() {
        clipboard.refresh()
        let isNew = clipboard.consumeClipboardChangeIfNew()
        guard let detected = clipboard.detectedURL,
              url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isNew else { return }
        if url != detected {
            url = detected
        } else if store.activePreview == nil && !store.isPreviewLoading {
            schedulePreview()
        }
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
        attachClipboardImage = false
    }

    func save() {
        guard canSave else { return }
        let rawURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = rawURL.isEmpty ? "https://clipboard.local/image" : rawURL
        let manualHandle = handle.isEmpty ? nil : handle
        let parsedTags = tags.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let capturedNotes = notes
        let image = (attachClipboardImage || rawURL.isEmpty) ? clipboard.imagePNGData : nil

        Task {
            if await store.savePost(
                rawURL: effectiveURL,
                manualHandle: manualHandle,
                tags: parsedTags,
                notes: capturedNotes,
                attachedImageData: image
            ) != nil {
                clear()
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
