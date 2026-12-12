// SPDX-License-Identifier: AGPL-3.0-or-later

import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let status = UILabel()
    private let done = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.numberOfLines = 0
        status.textAlignment = .center
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.text = "Saving to myPins…"
        done.setTitle("Done", for: .normal)
        done.addAction(UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }, for: .touchUpInside)
        done.isHidden = true
        let stack = UIStackView(arrangedSubviews: [status, done])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
        Task { await capture() }
    }

    private func capture() async {
        var count = 0
        do {
            guard let inbox = IncomingPin.sharedInbox else { throw IncomingPin.CaptureError.inboxUnavailable }
            let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
            for item in items {
                for provider in item.attachments ?? [] {
                    try await save(provider, to: inbox)
                    count += 1
                }
            }
            guard count > 0 else { throw IncomingPin.CaptureError.unsupported }
            extensionContext?.completeRequest(returningItems: nil)
        } catch {
            status.text = count == 0 ? error.localizedDescription : "\(count) shared to myPins. \(error.localizedDescription)"
            done.isHidden = false
        }
    }

    private func save(_ provider: NSItemProvider, to inbox: URL) async throws {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await loadURL(from: provider), ["http", "https"].contains(url.scheme ?? "") {
            try IncomingPin.queue(text: url.absoluteString, in: inbox)
            return
        }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if let type = types.first(where: { type in
            type.conforms(to: .data) && !type.conforms(to: .text) && !type.conforms(to: .url)
        }) {
            let name = provider.suggestedName
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { file, error in
                    do {
                        guard let file else { throw error ?? IncomingPin.CaptureError.unsupported }
                        try IncomingPin.queue(file: file, type: type, name: name, in: inbox)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            return
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = try? await loadURL(from: provider, type: .fileURL), url.isFileURL {
            try IncomingPin.queue(file: url, in: inbox)
            return
        }
        let text: String = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { value, error in
                if let value = value as? NSString { continuation.resume(returning: value as String) }
                else { continuation.resume(throwing: error ?? IncomingPin.CaptureError.unsupported) }
            }
        }
        try IncomingPin.queue(text: text, in: inbox)
    }

    private func loadURL(from provider: NSItemProvider, type: UTType = .url) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { value, error in
                if let url = value as? URL {
                    continuation.resume(returning: url)
                } else if let data = value as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: error ?? IncomingPin.CaptureError.unsupported)
                }
            }
        }
    }
}
