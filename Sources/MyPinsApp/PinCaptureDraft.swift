// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import CoreTransferable
import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

enum PastedPinContent: Transferable {
    case text(String)
    case image(Data)
    case file(PinAttachment)
    case folder(URL)

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .folder, shouldAttemptToOpenInPlace: true) { file in
            guard file.isOriginalFile else { throw CocoaError(.fileReadNoPermission) }
            return Self.folder(file.file)
        }
        FileRepresentation(importedContentType: .image) { file in
            try Self.loadFile(file.file)
        }
        DataRepresentation(importedContentType: .image) { data in
            Self.image(data)
        }
        ProxyRepresentation(importing: { (url: URL) in
            if url.isFileURL { return try Self.loadFile(url) }
            return Self.text(url.absoluteString)
        })
        ProxyRepresentation(importing: { (text: String) in Self.text(text) })
        FileRepresentation(importedContentType: .data) { file in
            try Self.loadFile(file.file)
        }
    }

    static func loadFile(_ url: URL) throws -> Self {
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { return .folder(url) }
        let attachment = try PinAttachment.load(from: url)
        if url.pathExtension.lowercased() == "webloc",
           let location = try? PropertyListSerialization.propertyList(from: attachment.data, options: [], format: nil),
           let link = (location as? [String: String])?["URL"] {
            return .text(link)
        }
        return .file(attachment)
    }
}

@MainActor
final class PinCaptureDraft: ObservableObject {
    @Published var url = "" {
        didSet {
            if url != oldValue {
                automaticChange = nil
                pasteFeedback = nil
                schedulePreview()
            }
        }
    }
    @Published var handle = ""
    @Published var tags = ""
    @Published var notes = ""
    @Published var folder: String?
    @Published var overrideFolder = false

    var destination: String? { overrideFolder ? folder : store.selectedFolder }
    @Published private(set) var capturedAttachment: PinAttachment?
    @Published private(set) var pasteFeedback: String?
    @Published private(set) var isSaving = false
    @Published var attachFile = false
    @Published var showOptions = false

    private let store: ClipStore
    private let basicClips: BasicClipsHandoff
    private var previewTask: Task<Void, Never>?
    private var automaticChange: Int?
    private var pendingFile: Int?

    private func discardAutomaticPreview() {
        guard automaticChange != nil, handle.isEmpty, tags.isEmpty, notes.isEmpty else { return }
        url = ""
        removeAttachment()
    }

    init(store: ClipStore, basicClips: BasicClipsHandoff) {
        self.store = store
        self.basicClips = basicClips
    }

    var pastedImageData: Data? {
        guard capturedAttachment?.kind == .image else { return nil }
        return capturedAttachment?.data
    }

    var canSave: Bool {
        store.isUnlocked && !isSaving && !store.isBusy
            && (!url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || capturedAttachment != nil)
    }

    private var isEmpty: Bool {
        url.isEmpty && capturedAttachment == nil && handle.isEmpty && tags.isEmpty && notes.isEmpty
    }

    func prefillFromClipboard() {
        guard store.isUnlocked, !isSaving else { return }
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard automaticChange != changeCount, pendingFile != changeCount else { return }
        discardAutomaticPreview()
        guard isEmpty else { return }
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny { return }
        let privateTypes = [
            NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
            NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        ]
        guard pasteboard.availableType(from: privateTypes) == nil else { return }

        if pasteboard.availableType(from: [.fileURL]) != nil {
            let files = pasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
            ) as? [URL] ?? []
            if files.count == 1, let file = files.first {
                pendingFile = changeCount
                let vaultURL = store.vaultStatus?.vaultURL
                Task {
                    defer { if pendingFile == changeCount { pendingFile = nil } }
                    let item = await Task.detached(priority: .userInitiated) {
                        try? PastedPinContent.loadFile(file)
                    }.value
                    guard let item, isEmpty, store.isUnlocked, store.vaultStatus?.vaultURL == vaultURL,
                          pasteboard.changeCount == changeCount else { return }
                    if paste([item], automatic: true) { automaticChange = changeCount }
                }
            }
        } else if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            if paste([.image(data)], automatic: true) { automaticChange = changeCount }
        } else if let text = pasteboard.string(forType: .URL) ?? pasteboard.string(forType: .string),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if paste([.text(text)], automatic: true) { automaticChange = changeCount }
        }
    }

    @discardableResult
    func paste(_ items: [PastedPinContent], automatic: Bool = false) -> Bool {
        guard !isSaving, automatic || !store.isBusy else { return false }
        if !automatic { discardAutomaticPreview() }
        automaticChange = nil
        pasteFeedback = nil
        for item in items {
            switch item {
            case .folder: continue
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                url = ImportArguments.linkList(trimmed) == nil ? (PostExtractor.normalizeInputURL(trimmed)?.absoluteString ?? trimmed) : trimmed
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
        pasteFeedback = "Choose text, a web link, or a file."
        return false
    }

    func drop(_ items: [PastedPinContent]) -> Bool {
        guard canReceiveDrop() else { return false }
        guard !items.isEmpty else { return false }
        if items.count > 1 || items.contains(where: { if case .folder = $0 { return true }; return false }) {
            importDrop(items, target: destination)
            return true
        }
        guard paste(items) else { return false }
        save()
        return true
    }

    func drop(urls: [URL]) -> Bool {
        guard canReceiveDrop(), !urls.isEmpty,
              urls.allSatisfy({ $0.isFileURL || ["http", "https"].contains($0.scheme?.lowercased() ?? "") }) else { return false }
        importDrop([], urls: urls, target: destination)
        return true
    }

    func drop(_ items: [PastedPinContent], into collection: String) -> Bool {
        guard !items.isEmpty, store.isUnlocked, !isSaving, !store.isBusy, store.folders.contains(collection) else {
            return false
        }
        importDrop(items, target: collection, requiresExistingCollection: true)
        return true
    }

    private func importDrop(_ items: [PastedPinContent], urls: [URL] = [], target: String?,
                            requiresExistingCollection: Bool = false) {
        let root = store.vaultStatus?.vaultURL
        isSaving = true
        Task {
            defer { isSaving = false }
            var count = 0, failures = 0
            let duplicates = DuplicateSession(multiple: items.count + urls.count > 1)
            for index in 0..<(items.count + urls.count) {
                guard store.isUnlocked, store.vaultStatus?.vaultURL == root else { break }
                if requiresExistingCollection, let target, !store.folders.contains(target) {
                    failures += items.count + urls.count - index
                    break
                }
                do {
                    let item: PastedPinContent
                    if index < items.count { item = items[index] }
                    else {
                        let url = urls[index - items.count]
                        pasteFeedback = "Reading \(index + 1) of \(urls.count)"
                        item = try await Task.detached {
                            if url.isFileURL { return try PastedPinContent.loadFile(url) }
                            return PastedPinContent.text(url.absoluteString)
                        }.value
                        guard store.isUnlocked, store.vaultStatus?.vaultURL == root else { return }
                    }
                    let saved: Clip?
                    switch item {
                    case .folder(let url):
                        pasteFeedback = "Reading folder…"
                        let result = try await store.importFolder(url, destination: target, asCollection: false) { i, total in
                            self.pasteFeedback = "Saving \(i) of \(total)"
                        }
                        count += result.saved
                        failures += result.failed
                        continue
                    case .text(let text):
                        saved = await store.savePost(rawURL: text, folder: target, duplicates: duplicates)
                    case .file(let file):
                        saved = await store.savePost(rawURL: Clip.clipboardFileURL, folder: target, attachedFile: file, duplicates: duplicates)
                    case .image(let data):
                        saved = await store.savePost(rawURL: Clip.clipboardFileURL, folder: target, attachedImageData: data, duplicates: duplicates)
                    }
                    if saved != nil { count += 1 } else { failures += 1 }
                } catch { failures += 1 }
            }
            count -= duplicates.skipped
            pasteFeedback = failures > 0 ? "\(count) saved · \(failures) failed" : "\(count) pins saved"
            if count > 0 { basicClips.requestSync(using: store) }
        }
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
        discardAutomaticPreview()
        guard isEmpty else {
            pasteFeedback = "Save or clear the current pin before dropping another."
            return false
        }
        return true
    }

    func removeAttachment() {
        automaticChange = nil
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
        folder = nil
        overrideFolder = false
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
        let capturedFolder = destination
        if attachment == nil, let links = ImportArguments.linkList(rawURL) {
            let root = store.vaultStatus?.vaultURL
            isSaving = true
            Task {
                defer { isSaving = false }
                let duplicates = DuplicateSession(multiple: true)
                var pending = links[...]
                for link in links {
                    guard store.isUnlocked, store.vaultStatus?.vaultURL == root, !Task.isCancelled else { break }
                    pasteFeedback = "Saving \(links.count - pending.count + 1) of \(links.count)"
                    guard await store.savePost(rawURL: link, manualHandle: manualHandle, tags: parsedTags,
                                               notes: capturedNotes, folder: capturedFolder, keepLinkOnFailure: true, duplicates: duplicates) != nil else { break }
                    pending = pending.dropFirst()
                }
                guard store.vaultStatus?.vaultURL == root, store.isUnlocked else { return }
                if url.trimmingCharacters(in: .whitespacesAndNewlines) == rawURL {
                    if pending.isEmpty { clear() } else { url = pending.joined(separator: "\n") }
                }
                pasteFeedback = "\(links.count - pending.count - duplicates.skipped) of \(links.count) saved"
                if pending.count < links.count { basicClips.requestSync(using: store) }
            }
            return
        }
        isSaving = true

        Task {
            defer { isSaving = false }
            let duplicates = DuplicateSession()
            if await store.savePost(
                rawURL: effectiveURL,
                manualHandle: manualHandle,
                tags: parsedTags,
                notes: capturedNotes,
                folder: capturedFolder,
                attachedFile: attachment,
                archiveInBackground: true, duplicates: duplicates
            ) != nil {
                if duplicates.skipped > 0 { pasteFeedback = AppLanguage.text("Skipped"); return }
                clear()
                pasteFeedback = "Pin saved"
                basicClips.requestSync(using: store)
            }
        }
    }

    private func schedulePreview() {
        previewTask?.cancel()
        store.clearPreview()
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ImportArguments.linkList(trimmed) == nil, PostExtractor.normalizeInputURL(trimmed) != nil else { return }
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled, !store.isBusy else { return }
            store.loadPreview(for: trimmed)
        }
    }
}
