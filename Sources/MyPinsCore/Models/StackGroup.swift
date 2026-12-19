// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct StackGroup: Identifiable, Equatable {
    let id: String
    var ids: [UUID]

    static func scope(_ clips: [Clip], path: [String]) -> (path: [String], pins: [Clip], groups: [StackGroup]) {
        var prefix = path
        while !prefix.isEmpty && !clips.contains(where: { ($0.stackPath ?? []).starts(with: prefix) }) {
            prefix.removeLast()
        }
        let pins = prefix.isEmpty ? clips : clips.filter { ($0.stackPath ?? []).starts(with: prefix) }
        var children: [String: [UUID]] = [:]
        for pin in pins {
            guard let components = pin.stackPath, components.count > prefix.count else { continue }
            children[components[prefix.count], default: []].append(pin.id)
        }
        return (prefix, pins, children.map { StackGroup(id: $0.key, ids: $0.value) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending })
    }

    static func change(_ path: [String]?, under parent: [String], to name: String?) -> [String]? {
        var next = path ?? []
        guard next.starts(with: parent) else { return path }
        if let name {
            guard next.count < 32, next.dropFirst(parent.count).first != name else { return path }
            next.insert(name, at: parent.count)
        } else if next.count > parent.count {
            next.remove(at: parent.count)
        }
        return next.isEmpty ? nil : next
    }
}

struct StackPicker: View {
    @ObservedObject var store: ClipStore
    var body: some View {
        let path = store.stackPath
        if !path.isEmpty || !store.stackChildren.isEmpty {
            Menu {
                if !path.isEmpty {
                    Button("All Stacks", systemImage: "square.grid.2x2") { store.showStack([]) }
                    Button("Back One Level", systemImage: "chevron.backward") { store.showStack(Array(path.dropLast())) }
                    Button("Select All in View (\(store.clips.count))", systemImage: "checkmark.circle") {
                        store.selecting = true
                        store.selection = Set(store.clips.map(\.id))
                    }
                    Divider()
                }
                ForEach(store.stackChildren) { group in
                    Button("\(group.id) (\(group.ids.count))", systemImage: "square.stack") {
                        store.showStack(path + [group.id])
                    }
                }
            } label: {
                Label(path.last ?? AppLanguage.text("Stacks"), systemImage: "square.stack.3d.up")
                    .lineLimit(1).frame(maxWidth: path.isEmpty ? 76 : 130)
            }
            .fixedSize(horizontal: false, vertical: true)
            .help(path.isEmpty ? "Browse stacks" : path.joined(separator: " › "))
        }
    }
}
