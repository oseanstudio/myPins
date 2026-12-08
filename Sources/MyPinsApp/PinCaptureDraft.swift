// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import CoreTransferable
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

struct PinCaptureImage: Sendable {
    let data: Data
    let mimeType: String

    static func load(from file: URL) throws -> Self {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let resource = try file.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey])
        guard resource.isRegularFile == true, let type = resource.contentType,
              type.conforms(to: .image), let mimeType = type.preferredMIMEType else {
            throw CocoaError(.fileReadUnknown)
        }
        return Self(data: try Data(contentsOf: file), mimeType: mimeType)
    }
}

enum PastedPinContent: Transferable {
    case link(String)
    case image(Data)
    case imageFile(PinCaptureImage)

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            Self.imageFile(try PinCaptureImage.load(from: file.file))
        }
        DataRepresentation(importedContentType: .image) { data in
            Self.image(data)
        }
        ProxyRepresentation(importing: { (url: URL) in
            if url.isFileURL { return Self.imageFile(try PinCaptureImage.load(from: url)) }
            return Self.link(url.absoluteString)
        })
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
    @Published private(set) var capturedImage: PinCaptureImage?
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

    var pastedImageData: Data? { capturedImage?.data }

    var canSave: Bool {
        !isSaving && !store.isBusy && (!url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || capturedImage != nil)
    }

    @discardableResult
    func paste(_ items: [PastedPinContent]) -> Bool {
        guard !isSaving, !store.isBusy else { return false }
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
                return true
            case .image(let data):
                guard let image = NSBitmapImageRep(data: data),
                      let png = image.representation(using: .png, properties: [:]) else { continue }
                capturedImage = PinCaptureImage(data: png, mimeType: "image/png")
                attachPastedImage = true
                return true
            case .imageFile(let image):
                guard !image.data.isEmpty, NSImage(data: image.data) != nil else { continue }
                capturedImage = image
                attachPastedImage = true
                return true
            }
        }
        pasteFeedback = "Choose a web link or image."
        return false
    }

    func drop(_ items: [PastedPinContent]) -> Bool {
        guard !isSaving, !store.isBusy else { return false }
        guard !canSave, handle.isEmpty, tags.isEmpty, notes.isEmpty else {
            pasteFeedback = "Save or clear the current pin before dropping another."
            return false
        }
        guard items.count == 1 else {
            pasteFeedback = "Drop one link or image at a time."
            return false
        }
        guard paste(items) else { return false }
        save()
        return true
    }

    func removePastedImage() {
        capturedImage = nil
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
        let image = (attachPastedImage || rawURL.isEmpty) ? capturedImage : nil
        let originalLink = PostExtractor.normalizeInputURL(rawURL).flatMap { BasicClipsShortcut.webURL($0) }
        let needsLocalMetadata = manualHandle != nil || !parsedTags.isEmpty || !capturedNotes.isEmpty
        isSaving = true

        Task {
            defer { isSaving = false }
            var deliveryIssue: String?
            if !needsLocalMetadata, rawURL.isEmpty || originalLink != nil {
                do {
                    if try await basicClips.saveCapture(link: originalLink, image: image) {
                        clear()
                        pasteFeedback = "Saved in BasicClips."
                        return
                    }
                } catch {
                    deliveryIssue = error.localizedDescription
                }
            }
            if await store.savePost(
                rawURL: effectiveURL,
                manualHandle: manualHandle,
                tags: parsedTags,
                notes: capturedNotes,
                attachedImageData: image?.data,
                attachedImageMime: image?.mimeType ?? "image/png"
            ) != nil {
                clear()
                if let deliveryIssue { pasteFeedback = "Saved in myPins. \(deliveryIssue)" }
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
