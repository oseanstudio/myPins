// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let languages = ["en", "fr", "de", "es", "it", "uk", "zh-Hans", "ja"]
var keys: Set<String>?
for language in languages {
    let folder = resources.appendingPathComponent(language + ".lproj")
    let data = try Data(contentsOf: folder.appendingPathComponent("Localizable.strings"))
    guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
          let bundle = Bundle(url: folder) else { fatalError("Invalid \(language) language bundle") }
    if let keys { precondition(keys == Set(values.keys), "Missing strings for \(language)") }
    else { keys = Set(values.keys) }
    for (key, value) in values {
        precondition(!value.isEmpty && bundle.localizedString(forKey: key, value: "__missing__", table: nil) == value)
    }
    precondition(values["Favorites"] != nil && values["Connect iCloud Drive"] != nil)
    print("Verified \(values.count) translations in \(language) for \(resources.lastPathComponent)")
}
