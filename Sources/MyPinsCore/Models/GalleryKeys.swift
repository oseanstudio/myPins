// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

enum GalleryAction: String, CaseIterable, Identifiable {
    case inspect = "Info"
    case author = "Author"
    case tags = "Tags"
    case notes = "Notes"
    case link = "Source URL"
    case collection = "Collection Info"
    case favorite = "Toggle Favorite"
    case copy = "Copy Item Links"
    case similar = "Show Similar Images"
    case analyze = "Refresh Suggested Tags"
    case navigate = "Show in Collection"
    case thumbnail = "Refresh Thumbnails"

    var id: String { rawValue }
    static let defaults = "iatmucflsrgo"
    static let letters = "abcdefghijklmnopqrstuvwxyz"
    static func bindings(_ input: String) -> [Character] {
        guard input.count == allCases.count, input.allSatisfy({ letters.contains($0) || $0 == "-" }),
              Set(input.filter { $0 != "-" }).count == input.filter({ $0 != "-" }).count else { return Array(defaults) }
        return Array(input)
    }
    static func assign(_ letter: Character, at index: Int, in input: String) -> String {
        var keys = bindings(input)
        guard keys.indices.contains(index), letters.contains(letter) || letter == "-" else { return String(keys) }
        if letter != "-", let old = keys.firstIndex(of: letter) { keys[old] = keys[index] }
        keys[index] = letter
        return String(keys)
    }
}

public func galleryInfoKey(in defaults: UserDefaults = .standard) -> String? {
    let keys = GalleryAction.bindings(defaults.string(forKey: "galleryKeys") ?? GalleryAction.defaults)
    guard let key = keys.first, key != "-" else { return nil }
    return String(key)
}

struct GalleryKeySettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("galleryKeys") private var mapping = GalleryAction.defaults
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(GalleryAction.allCases.enumerated()), id: \.offset) { index, action in
                        Picker(action.rawValue, selection: Binding<String>(
                            get: { String(GalleryAction.bindings(mapping)[index]) },
                            set: { if let key = $0.first { mapping = GalleryAction.assign(key, at: index, in: mapping) } }
                        )) {
                            Text("Off").tag("-")
                            ForEach(Array(GalleryAction.letters), id: \.self) { letter in
                                Text(String(letter).uppercased()).tag(String(letter))
                            }
                        }.pickerStyle(.menu)
                    }
                } footer: {
                    Text("These keys work while the gallery has focus. Select a pin first. Choosing an assigned letter swaps the two keys.")
                }
                Button("Restore Defaults") { mapping = GalleryAction.defaults }
            }
            .formStyle(.grouped)
            .navigationTitle("Gallery Shortcuts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 420, height: 530)
        #endif
    }
}