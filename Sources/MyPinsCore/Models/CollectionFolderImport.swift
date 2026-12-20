// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension ClipStore {
    /// Preserve folder structure for a sidebar drop. A gallery drop keeps the current destination.
    @MainActor public func importFolder(_ root: URL, destination: String?, asCollection: Bool,
                                        progress: (Int, Int) -> Void) async throws -> (saved: Int, failed: Int) {
        guard isUnlocked, let library = vaultStatus?.vaultURL, !isBusy else { throw CocoaError(.fileReadNoPermission) }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        let finderTags = UserDefaults.standard.object(forKey: "readFinderTags") as? Bool ?? true
        let scan = Task.detached(priority: .utility) {
            try ReferenceItem.inventory(root, readFinderTags: finderTags)
        }
        let listing = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
        func check() throws {
            try Task.checkCancellation()
            guard isUnlocked, vaultStatus?.vaultURL == library else { throw CancellationError() }
        }
        try check()
        let name = root.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = [destination, name].compactMap { $0 }.joined(separator: "/")
        if asCollection {
            guard !name.isEmpty, !name.contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
            await saveCollections(folders + [parent] + listing.folders.map { parent + "/" + $0 })
        }
        let duplicates = DuplicateSession(multiple: listing.items.count > 1)
        var saved = 0, failed = 0
        for (index, file) in listing.items.enumerated() {
            try check()
            progress(index + 1, listing.items.count)
            let attachment = try? await Task.detached(priority: .utility) { try PinAttachment.load(from: file.id) }.value
            try check()
            let path = asCollection ? [parent, file.folders.first].compactMap { $0 }.joined(separator: "/") : destination
            if let attachment, await savePost(rawURL: Clip.clipboardFileURL, tags: file.tags,
                                              folder: path, attachedFile: attachment, duplicates: duplicates) != nil {
                saved += 1
            } else { failed += 1 }
        }
        return (saved - duplicates.skipped, failed)
    }
}

struct CollectionFolderDrop: ViewModifier {
    @ObservedObject var store: ClipStore
    @State private var job: Task<Void, Never>?
    @State private var message = ""
    @State private var targeted = false

    func body(content: Content) -> some View {
        VStack(alignment: .leading) {
            content
                .contentShape(Rectangle())
                .background(targeted ? Color.accentColor.opacity(0.15) : Color.clear)
                .dropDestination(for: URL.self) { urls, _ in
                    guard job == nil, !store.isBusy, store.isUnlocked, !urls.isEmpty,
                          urls.allSatisfy({ $0.isFileURL && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
                    else { return false }
                    message = AppLanguage.text("Reading folder…")
                    let library = store.vaultStatus?.vaultURL
                    job = Task {
                        defer { job = nil }
                        var saved = 0, failed = 0
                        for url in urls {
                            guard store.isUnlocked, store.vaultStatus?.vaultURL == library, !Task.isCancelled else { break }
                            do {
                                let result = try await store.importFolder(url, destination: nil, asCollection: true) { index, total in
                                    message = "\(url.lastPathComponent) · \(index)/\(total)"
                                }
                                saved += result.saved
                                failed += result.failed
                            } catch is CancellationError { break }
                            catch { message = error.localizedDescription; return }
                        }
                        if !Task.isCancelled { message = "\(saved) saved · \(failed) failed" }
                    }
                    return true
                } isTargeted: { targeted = $0 }
            if !message.isEmpty {
                HStack {
                    Text(verbatim: message).font(.caption).lineLimit(2)
                    Spacer()
                    if job != nil {
                        Button("Stop") { job?.cancel(); message = "" }
                    } else {
                        Button("Close", systemImage: "xmark") { message = "" }.labelStyle(.iconOnly)
                    }
                }
            }
        }
        .onDisappear { job?.cancel(); message = "" }
    }
}
