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
                    try await PinProvider.save(provider, to: inbox)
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
}
