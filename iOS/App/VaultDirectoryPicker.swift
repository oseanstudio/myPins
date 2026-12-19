// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct VaultDirectoryPicker: UIViewControllerRepresentable {
    let selected: ([URL]) -> Void
    let cancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        #if LIVECONTAINER
        let controller = MyPinsFolderPicker()
        #else
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        #endif
        controller.title = "Choose myPins in iCloud Drive"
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
    static let instructions = "Choose the myPins folder in iCloud Drive."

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
