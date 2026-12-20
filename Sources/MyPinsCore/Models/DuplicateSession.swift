// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
#if os(macOS)
import AppKit
#endif

/// Explicitly passed only by interactive captures. Background imports never block on a prompt.
@MainActor public final class DuplicateSession {
    public enum Response: String, CaseIterable, Sendable {
        case reuse = "Use Existing"
        case separate = "Save Another Copy"
        case skip = "Skip"
        case skipAll = "Skip All Duplicates"
        case later = "Ask Later"
    }

    public typealias Answer = @MainActor (String, Bool) -> (Response, Bool)
    private let multiple: Bool
    private let answer: Answer?
    private var skipRest = false
    public private(set) var skipped = 0

    public init(multiple: Bool = false, answer: Answer? = nil) {
        self.multiple = multiple
        self.answer = answer
    }

    func resolve(_ title: String, defaults: UserDefaults, key: String) -> Response {
        if skipRest { skipped += 1; return .skip }
        let result: (Response, Bool)
        if let answer {
            result = answer(title, multiple)
        } else {
            #if os(macOS)
            guard NSApp != nil else { return .separate }
            let alert = NSAlert()
            alert.messageText = AppLanguage.text("Already in Library")
            alert.informativeText = String(title.prefix(160))
            let choices: [Response] = multiple ? [.reuse,.separate,.skip,.skipAll] : [.reuse,.separate,.skip]
            for option in choices {
                let button = alert.addButton(withTitle: AppLanguage.text(option.rawValue))
                if option == .skip { button.keyEquivalent = "\u{1b}" }
            }
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = AppLanguage.text("Remember for this type")
            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            result = (choices.indices.contains(index) ? choices[index] : .skip, alert.suppressionButton?.state == .on)
            #else
            return .separate
            #endif
        }
        if result.0 == .skipAll { skipRest = true }
        if result.0 == .skipAll || result.0 == .skip { skipped += 1; return .skip }
        if result.1 && result.0 != .later {
            defaults.set(result.0 == .reuse, forKey: key)
            defaults.set(false, forKey: "ask." + key)
        }
        return result.0
    }
}
