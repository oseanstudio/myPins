// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import CoreTransferable
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

enum PastedPinContent: Transferable {
    case link(String)
    case image(Data)
    case file(PinAttachment)

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try Self.loadFile(file.file)
        }
        DataRepresentation(importedContentType: .image) { data in
            Self.image(data)
        }
        ProxyRepresentation(importing: { (url: URL) in
            if url.isFileURL { return try Self.loadFile(url) }
            return Self.link(url.absoluteString)
        })
        ProxyRepresentation(importing: { (text: String) in Self.link(text) })
        FileRepresentation(importedContentType: .data) { file in
            try Self.loadFile(file.file)
        }
    }

    static func loadFile(_ url: URL) throws -> Self {
        let attachment = try PinAttachment.load(from: url)
        if url.pathExtension.lowercased() == "webloc",
           let location = try? PropertyListSerialization.propertyList(from: attachment.data, options: [], format: nil),
           let link = (location as? [String: String])?["URL"] {
            return .link(link)
        }
        return .file(attachment)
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
    @Published private(set) var capturedAttachment: PinAttachment?
    @Published private(set) var pasteFeedback: String?
    @Published private(set) var isSaving = false
    @Published var attachFile = false
    @Published var showOptions = false

    private let store: ClipStore
    private let basicClips: BasicClipsHandoff
    private var previewTask: Task<Void, Never>?

    init(store: ClipStore, basicClips: BasicClipsHandoff) {
        self.store = store
        self.basicClips = basicClips
    }

    var pastedImageData: Data? {
        guard capturedAttachment?.kind == .image else { return nil }
        return capturedAttachment?.data
    }

    var canSave: Bool {
        !isSaving && !store.isBusy && (!url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || capturedAttachment != nil)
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
                capturedAttachment = PinAttachment(data: png, mimeType: "image/png")
                attachFile = true
                return true
            case .file(let attachment):
                capturedAttachment = attachment
                attachFile = true
                return true
            }
        }
        pasteFeedback = "Choose a web link or file."
        return false
    }

    func drop(_ items: [PastedPinContent]) -> Bool {
        guard canReceiveDrop() else { return false }
        guard items.count == 1 else {
            pasteFeedback = "Drop one link or file at a time."
            return false
        }
        guard paste(items) else { return false }
        save()
        return true
    }

    func drop(file: URL) -> Bool {
        guard canReceiveDrop() else { return false }
        let vaultURL = store.vaultStatus?.vaultURL
        isSaving = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try PastedPinContent.loadFile(file) }
            }.value
            isSaving = false
            guard store.vaultStatus?.vaultURL == vaultURL, store.isUnlocked else {
                pasteFeedback = "Drop the file again after opening the vault you want to use."
                return
            }
            switch result {
            case .success(let item):
                _ = drop([item])
            case .failure(let error):
                pasteFeedback = error.localizedDescription
            }
        }
        return true
    }

    private func canReceiveDrop() -> Bool {
        guard store.isUnlocked, !isSaving, !store.isBusy else { return false }
        guard !canSave, handle.isEmpty, tags.isEmpty, notes.isEmpty else {
            pasteFeedback = "Save or clear the current pin before dropping another."
            return false
        }
        return true
    }

    func removeAttachment() {
        capturedAttachment = nil
        attachFile = false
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
        removeAttachment()
        pasteFeedback = nil
    }

    func save() {
        guard canSave else { return }
        let rawURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachment = (attachFile || rawURL.isEmpty) ? capturedAttachment : nil
        let localURL = attachment?.kind == .image ? Clip.clipboardImageURL : Clip.clipboardFileURL
        let effectiveURL = rawURL.isEmpty ? localURL : rawURL
        let manualHandle = Clip.normalizeHandle(handle)
        let parsedTags = tags.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let capturedNotes = notes
        let originalLink = PostExtractor.normalizeInputURL(rawURL).flatMap { BasicClipsShortcut.webURL($0) }
        let needsLocalMetadata = manualHandle != nil || !parsedTags.isEmpty || !capturedNotes.isEmpty
        isSaving = true

        Task {
            defer { isSaving = false }
            var deliveryIssue: String?
            if !needsLocalMetadata, rawURL.isEmpty || originalLink != nil {
                do {
                    if try await basicClips.saveCapture(link: originalLink, attachment: attachment) {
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
                attachedFile: attachment
            ) != nil {
                clear()
                pasteFeedback = deliveryIssue.map { "Saved in myPins. \($0)" } ?? "Saved in myPins."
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
