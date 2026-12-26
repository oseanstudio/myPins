// SPDX-License-Identifier: AGPL-3.0-or-later

#if os(macOS)
import AppKit
import UniformTypeIdentifiers

/// Sends links and files through the same Launch Services interface as a drop on the Dock.
public enum BasicClipsDrop {
    static let webLocationType = UTType(importedAs: "com.apple.web-internet-location")

    @MainActor
    public static func canOpen(_ url: URL, with app: URL) -> Bool {
        if lists(app, in: NSWorkspace.shared.urlsForApplications(toOpen: url)) { return true }
        guard !url.isFileURL, let scheme = url.scheme,
              let types = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        else { return false }
        // An app can declare a scheme before Launch Services lists it among the preferred handlers.
        return types.contains { type in
            guard let role = type["CFBundleTypeRole"] as? String, ["Viewer", "Editor", "Shell"].contains(role),
                  let schemes = type["CFBundleURLSchemes"] as? [String] else { return false }
            return schemes.contains { $0.caseInsensitiveCompare(scheme) == .orderedSame }
        }
    }

    @MainActor
    public static func canOpen(_ type: UTType, with app: URL) -> Bool {
        lists(app, in: NSWorkspace.shared.urlsForApplications(toOpen: type))
    }

    public static func acceptsWebLocationFiles(_ app: URL) -> Bool {
        let types = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleDocumentTypes")
        return declaresWebLocation(in: types as? [[String: Any]] ?? [])
    }

    static func declaresWebLocation(in types: [[String: Any]]) -> Bool {
        // A generic file handler may archive a .webloc as an attachment rather than import its link.
        types.contains { type in
            guard let role = type["CFBundleTypeRole"] as? String,
                  ["Viewer", "Editor", "Shell"].contains(role) else { return false }
            if let identifiers = type["LSItemContentTypes"] as? [String] {
                return identifiers.contains(webLocationType.identifier)
            }
            return (type["CFBundleTypeExtensions"] as? [String])?.contains("webloc") == true
        }
    }

    static func lists(_ app: URL, in handlers: [URL]) -> Bool {
        handlers.contains { $0.standardizedFileURL.path == app.standardizedFileURL.path }
    }

    public static func webLocationData(for link: URL) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: ["URL": link.absoluteString], format: .xml, options: 0
        )
    }

    /// Launch Services can confirm delivery to the app. It cannot confirm the clip was saved.
    @MainActor
    public static func send(_ item: URL, to app: URL) async throws -> BasicClipsReceipts.State {
        guard canOpen(item, with: app) ||
                (item.isFileURL && item.pathExtension == "webloc" && acceptsWebLocationFiles(app)) else {
            throw DropError.unsupported
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.promptsUserIfNeeded = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open([item], withApplicationAt: app, configuration: configuration) { @Sendable running, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if running == nil {
                    continuation.resume(throwing: DropError.openFailed)
                } else {
                    continuation.resume()
                }
            }
        }
        return .handedOff
    }

    private enum DropError: LocalizedError {
        case unsupported
        case openFailed

        var errorDescription: String? {
            switch self {
            case .unsupported: "This version of BasicClips doesn’t accept this item directly."
            case .openFailed: "macOS could not deliver an item to BasicClips."
            }
        }
    }
}
#endif
