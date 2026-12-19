// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Present Files directly so UIKit owns the picker lifecycle. Keep the
// presenter mounted across library refreshes and both dismissal paths.
struct VaultDirectoryPicker: UIViewControllerRepresentable {
    @Binding var requested: Bool
    let selected: ([URL]) -> Void

    func makeUIViewController(context: Context) -> Presenter { Presenter() }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.request = self
        presenter.presentIfNeeded()
    }

    @MainActor
    final class Presenter: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var request: VaultDirectoryPicker?
        private weak var active: UIDocumentPickerViewController?
        private var finishing = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentIfNeeded()
        }

        func presentIfNeeded() {
            guard request?.requested == true, !finishing, active == nil,
                  viewIfLoaded?.window != nil, presentedViewController == nil else { return }
            #if LIVECONTAINER
            let picker = MyPinsFolderPicker()
            #else
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            #endif
            active = picker
            picker.delegate = self
            picker.modalPresentationStyle = .pageSheet
            picker.sheetPresentationController?.prefersGrabberVisible = true
            picker.presentationController?.delegate = self
            present(picker, animated: true) { [weak self, weak picker] in
                guard let picker, let self, self.active === picker else { return }
                // Keep a separate exit even when the Files service stops responding.
                let close = UIButton(type: .system)
                close.configuration = .bordered()
                close.setTitle("Close", for: .normal)
                close.addTarget(self, action: #selector(self.closePicker), for: .touchUpInside)
                close.translatesAutoresizingMaskIntoConstraints = false
                picker.additionalSafeAreaInsets.bottom += 52
                picker.view.addSubview(close)
                let guide = picker.view.safeAreaLayoutGuide
                NSLayoutConstraint.activate([
                    close.topAnchor.constraint(equalTo: guide.bottomAnchor, constant: 4),
                    close.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
                    close.heightAnchor.constraint(equalToConstant: 44),
                    close.widthAnchor.constraint(greaterThanOrEqualToConstant: 100)
                ])
            }
        }

        @objc private func closePicker() {
            if let active { finish(active, urls: nil) }
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard let picker = presentationController.presentedViewController as? UIDocumentPickerViewController else { return }
            finish(picker, urls: nil)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(controller, urls: urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(controller, urls: nil)
        }

        private func finish(_ picker: UIDocumentPickerViewController, urls: [URL]?) {
            guard active === picker, !finishing else { return }
            finishing = true
            request?.requested = false
            let done = { [weak self] in
                guard let self else { return }
                self.active = nil
                self.finishing = false
                if let urls { self.request?.selected(urls) }
            }
            if let transition = picker.transitionCoordinator, picker.isBeingDismissed,
               transition.animate(alongsideTransition: nil, completion: { _ in done() }) { return }
            if let owner = picker.presentingViewController, owner.presentedViewController === picker {
                owner.dismiss(animated: true, completion: done)
            } else {
                done()
            }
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
