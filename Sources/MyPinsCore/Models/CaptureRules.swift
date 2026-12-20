// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

public enum CaptureMode: String, CaseIterable, Sendable {
    case media = "Save Media"
    case link = "Link Only"
    case both = "Media and Link Card"
    case ask = "Ask Each Time"
}

enum CaptureService: String, CaseIterable {
    case instagram = "Instagram", x = "X", pinterest = "Pinterest", youtube = "YouTube"
    var key: String { "capture.service." + rawValue }
    static func match(_ url: URL) -> Self? {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return nil }
        let names: [(Self, [String])] = [
            (.instagram, ["instagram.com", "instagr.am"]), (.x, ["twitter.com", "x.com"]),
            (.pinterest, ["pinterest.com", "pin.it"]), (.youtube, ["youtube.com", "youtu.be", "youtube-nocookie.com"])
        ]
        return names.first { entry in entry.1.contains { host == $0 || host.hasSuffix("." + $0) } }?.0
    }
}

extension ClipStore {
    public func captureMode(for input: String) -> CaptureMode {
        guard let url = PostExtractor.normalizeInputURL(input),
              let service = CaptureService.match(url),
              let value = appearance.string(forKey: service.key) else { return .media }
        return CaptureMode(rawValue: value) ?? .media
    }
}

public struct CaptureRules: View {
    @ObservedObject var store: ClipStore
    public init(store: ClipStore) { self.store = store }

    public var body: some View {
        SampleMenu(store: store)
        RuleFields().defaultAppStorage(store.appearance).id(ObjectIdentifier(store.appearance))
    }
}

private struct RuleFields: View {
    @AppStorage("reuseLocalFiles") private var files = false
    @AppStorage("reuseWebLinks") private var links = false
    var body: some View {
        ForEach(CaptureService.allCases, id: \.self) { service in
            ServicePicker(service: service)
        }
        Toggle("Reuse identical file uploads", isOn: $files)
        Toggle("Reuse saved links", isOn: $links)
    }
}

private struct ServicePicker: View {
    let service: CaptureService
    @AppStorage private var mode: CaptureMode
    init(service: CaptureService) {
        self.service = service
        _mode = AppStorage(wrappedValue: .media, service.key)
    }
    var body: some View {
        Picker(selection: $mode) {
            ForEach(CaptureMode.allCases, id: \.self) { choice in
                Text(LocalizedStringKey(choice.rawValue)).tag(choice)
            }
        } label: { Text(verbatim: service.rawValue) }
        .pickerStyle(.menu)
    }
}
