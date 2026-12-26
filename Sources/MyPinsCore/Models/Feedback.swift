// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

struct SearchTiming {
    private var milliseconds: [Int] = []

    mutating func record(_ elapsed: Duration) {
        let parts = elapsed.components
        let rounded = max(0, min(60_000, parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000))
        milliseconds.append(Int(rounded))
        if milliseconds.count > 20 { milliseconds.removeFirst() }
    }

    func report(activePins: Int) -> String {
        let size: String
        switch activePins {
        case 0: size = "0"
        case 1..<100: size = "1–99"
        case 100..<1_000: size = "100–999"
        case 1_000..<10_000: size = "1,000–9,999"
        default: size = "10,000+"
        }
        let summary = "Active library pins: \(size)"
        let sorted = milliseconds.sorted()
        guard let maximum = sorted.last else { return summary }
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2] + 1) / 2
        return summary + "\nRecent searches: \(sorted.count) · median \(median) ms · max \(maximum) ms"
    }
}

public struct FeedbackButton: View {
    @ObservedObject private var store: ClipStore
    @State private var showing = false

    public init(store: ClipStore) {
        self.store = store
    }

    public var body: some View {
        Button("Send Feedback", systemImage: "bubble.left") { showing = true }
            .sheet(isPresented: $showing) { FeedbackView(store: store) }
    }
}

struct FeedbackView: View {
    @ObservedObject var store: ClipStore
    @State private var includeDiagnostics = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var report: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let basic = "myPins \(version) (\(build)) · \(system)"
        guard includeDiagnostics, store.isUnlocked else { return basic }
        return basic + "\n" + store.feedbackDiagnostics
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Send Feedback").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("GitHub issues are public. Review the draft before posting.")
                .foregroundStyle(.secondary)
            if store.isUnlocked { Toggle("Include App Diagnostics", isOn: $includeDiagnostics) }
            Text(verbatim: report)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open GitHub") { openDraft() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 440)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private func openDraft() {
        var url = URLComponents(string: "https://github.com/oseanstudio/myPins/issues/new")
        url?.queryItems = [URLQueryItem(name: "body", value: "\n\n---\n" + report)]
        if let destination = url?.url { openURL(destination) }
        dismiss()
    }
}
