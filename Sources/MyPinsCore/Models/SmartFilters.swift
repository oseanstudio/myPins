// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct SearchRule: Identifiable {
    let id = UUID()
    var field = "type"
    var value = "image"
    static let fields = ["type","tag","author","site","location","stack","color","shape","is","has",
                         "before","after","width","height","larger","smaller","longer","shorter"]
    static func label(_ field: String) -> String {
        switch field {
        case "location": "Collection"
        case "site": "Website"
        case "width": "Min. width (px)"
        case "height": "Min. height (px)"
        case "larger": "Over (MB)"
        case "smaller": "Under (MB)"
        case "longer": "Longer than (sec)"
        case "shorter": "Shorter than (sec)"
        case "before": "Saved before"
        case "after": "Saved since"
        default: field.capitalized
        }
    }
    var choices: [String] {
        switch field {
        case "type": ["image","video","audio","document","pdf","gif","note","link"]
        case "shape": ["landscape","portrait","square"]
        case "is": ["favorite","untagged","duplicate"]
        case "has": ["notes","tags","text"]
        default: []
        }
    }
    var hint: String {
        switch field {
        case "before","after": "YYYY-MM-DD"
        case "color": "#FF8844"
        case "site": "example.com"
        default: "Value"
        }
    }
    var expression: String? {
        let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, Self.fields.contains(field), choices.isEmpty || choices.contains(input) else { return nil }
        switch field {
        case "longer","shorter","width","height","larger","smaller":
            guard let number = Double(input), number.isFinite, number >= 0 else { return nil }
        case "before","after":
            guard (try? Date(input, strategy: .iso8601.year().month().day())) != nil else { return nil }
        case "color":
            guard ColorChip(input) != nil else { return nil }
        default: break
        }
        return field + ":" + (input.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? input)
    }
}

struct SmartFilters: View {
    @ObservedObject var store: ClipStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""
    @State private var rules = [SearchRule()]
    @State private var saving = false
    @State private var error = ""
    private var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var query: String {
        ([text.trimmingCharacters(in: .whitespacesAndNewlines)] + rules.compactMap(\.expression))
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Match all rules") {
                    TextField("Search text (optional)", text: $text)
                    ForEach($rules) { $rule in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Picker("Field", selection: $rule.field) {
                                    ForEach(SearchRule.fields, id: \.self) { field in
                                        Text(SearchRule.label(field)).tag(field)
                                    }
                                }.labelsHidden().onChange(of: rule.field) { _, _ in
                                    rule.value = rule.choices.first ?? ""
                                }
                                Spacer()
                                Button("Remove Rule", systemImage: "minus.circle", role: .destructive) {
                                    let id = rule.id
                                    rules.removeAll { $0.id == id }
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            if rule.choices.isEmpty {
                                TextField(rule.hint, text: $rule.value).textFieldStyle(.roundedBorder)
                            } else {
                                Picker("Value", selection: $rule.value) {
                                    ForEach(rule.choices, id: \.self) { Text($0.capitalized).tag($0) }
                                }.labelsHidden()
                            }
                        }
                    }
                    Button("Add Rule", systemImage: "plus") { rules.append(SearchRule()) }
                }
                Section("Save for later") {
                    TextField("Search name (optional)", text: $name)
                    if !label.isEmpty && store.searches[label] != nil {
                        Text("Choose a different name. This name is already in use.").foregroundStyle(.red)
                    }
                    Text("Size and duration rules use indexed media. Leave the name blank to apply once.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Filter Pins")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(LocalizedStringKey(label.isEmpty ? "Apply" : "Save & Apply")) {
                        let request = query, title = label
                        saving = true
                        Task {
                            defer { saving = false }
                            if !title.isEmpty {
                                await store.saveSearch(title, query: request)
                                guard store.searches[title] == request else {
                                    error = store.lastError ?? "Unable to save this search."
                                    return
                                }
                            }
                            store.selectedFilter = .all
                            store.selectedFolder = nil
                            store.searchQuery = request
                            store.showStack([])
                            dismiss()
                        }
                    }.disabled(query.isEmpty || rules.contains { $0.expression == nil } || store.searches[label] != nil)
                }
            }
        }
        .disabled(saving)
        #if os(macOS)
        .frame(width: 480, height: 560)
        #endif
    }
}