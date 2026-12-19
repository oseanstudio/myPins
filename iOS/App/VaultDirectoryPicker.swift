// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct VaultDirectoryPicker: UIViewControllerRepresentable {
    let selected: ([URL]) -> Void
    let cancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        // LiveContainer can widen .folder to [.item, .folder]. Allow the
        // selection circles in Files, then require exactly one directory.
        controller.allowsMultipleSelection = true
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: VaultDirectoryPicker
        init(_ parent: VaultDirectoryPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.selected(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.cancelled()
        }
    }
}

enum VaultFolderChoice {
    static let instructions = "In iCloud Drive, use … → Select and check the circle beside myPins, then tap Open. You can also drag the myPins folder from Files onto this screen."

    // A temporary copy would diverge silently from the Mac's library.
    static func drop(_ providers: [NSItemProvider], completion: @escaping @MainActor @Sendable (Data?) -> Void) -> Bool {
        guard providers.count == 1, let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.folder.identifier)
        }) else { return false }
        provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.folder.identifier) { url, inPlace, _ in
            guard inPlace, let url, url.startAccessingSecurityScopedResource() else {
                Task { @MainActor in completion(nil) }
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            let data = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            Task { @MainActor in completion(data) }
        }
        return true
    }
}
