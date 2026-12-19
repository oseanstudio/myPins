// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

public enum AppLanguage: String, CaseIterable, Sendable {
    case system, en, fr, de, es, it, uk, chinese = "zh-Hans", ja
    static let key = "myPins.interfaceLanguage"

    static func choice(in defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: key) ?? "") ?? .system
    }

    var locale: Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue)
    }

    var name: String {
        switch self {
        case .system: "System"
        case .en: "English"
        case .fr: "Français"
        case .de: "Deutsch"
        case .es: "Español"
        case .it: "Italiano"
        case .uk: "Українська"
        case .chinese: "简体中文"
        case .ja: "日本語"
        }
    }

    // AppKit menus and computed String labels do not read the SwiftUI locale.
    public static func text(_ key: String) -> String {
        let selected = choice(in: .standard)
        if selected == .system { return Bundle.main.localizedString(forKey: key, value: key, table: nil) }
        guard let path = Bundle.main.path(forResource: selected.rawValue, ofType: "lproj"),
              let language = Bundle(path: path) else { return key }
        return language.localizedString(forKey: key, value: key, table: nil)
    }
}

private struct InterfaceLanguage: ViewModifier {
    @AppStorage(AppLanguage.key) private var selection = AppLanguage.system
    func body(content: Content) -> some View {
        content.environment(\.locale, selection.locale)
    }
}

public extension View {
    func interfaceLanguage() -> some View { modifier(InterfaceLanguage()) }
}

public struct LanguagePicker: View {
    @AppStorage(AppLanguage.key) private var selection = AppLanguage.system
    public init() {}
    public var body: some View {
        Picker("Language", selection: $selection) {
            ForEach(AppLanguage.allCases, id: \.self) { language in
                if language == .system {
                    Text("System").tag(language)
                } else {
                    Text(verbatim: language.name).tag(language)
                }
            }
        }.pickerStyle(.menu)
    }
}
