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

struct RuleFields: View {
    var search = SettingSearch()
    @AppStorage("askBeforeTrash") private var askTrash = false
    @AppStorage("youtubeHeight") private var height = 0
    @AppStorage("capture.service.YouTube") private var youtube = CaptureMode.media

    var body: some View {
        ForEach(CaptureService.allCases, id: \.self) { service in
            if search.matches(service.rawValue, "capture service links media " + (service == .x ? "twitter" : "")) {
                ServicePicker(service: service)
            }
        }
        if youtube != .link && search.matches("YouTube Video", "download quality resolution preview height") {
            Picker("YouTube Video", selection: $height) {
                Text("Preview Only").tag(0)
                ForEach([360, 480, 720, 1080, 2160], id: \.self) { value in
                    Text(verbatim: "\u{2264} " + String(value) + "p").tag(value)
                }
            }.pickerStyle(.menu)
        }
        if search.matches("Ask Before Moving to Trash", "delete confirmation") {
            Toggle("Ask Before Moving to Trash", isOn: $askTrash)
        }
        if search.matches("Duplicate Files", "reuse copies") {
            DuplicatePicker(key: "reuseLocalFiles", label: "Duplicate Files")
        }
        if search.matches("Duplicate Links", "reuse copies") {
            DuplicatePicker(key: "reuseWebLinks", label: "Duplicate Links")
        }
    }
}

struct DuplicatePicker: View {
    @AppStorage private var ask: Bool
    @AppStorage private var reuse: Bool
    let label: String

    init(key: String, label: String) {
        self.label = label
        _ask = AppStorage(wrappedValue: false, "ask." + key)
        _reuse = AppStorage(wrappedValue: false, key)
    }

    var body: some View {
        Picker(selection: Binding(get: { ask ? 2 : (reuse ? 1 : 0) }, set: { value in
            reuse = value == 1
            ask = value == 2
        })) {
            Text("Save Another Copy").tag(0)
            Text("Use Existing").tag(1)
            Text("Ask Each Time").tag(2)
        } label: { Text(LocalizedStringKey(label)) }.pickerStyle(.menu)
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
