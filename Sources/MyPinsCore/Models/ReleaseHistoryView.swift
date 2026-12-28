// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

public struct ReleaseHistoryButton: View {
    private let includeBeta: Bool
    public init(includeBeta: Bool = false) {
        self.includeBeta = includeBeta
    }

    @State private var showing = false

    public var body: some View {
        Button("Version History", systemImage: "clock.arrow.circlepath") { showing = true }
            .sheet(isPresented: $showing) {
                ReleaseHistoryView(includeBeta: includeBeta)
                    .id(includeBeta)
                    #if os(macOS)
                    .frame(minWidth: 400, idealWidth: 460, minHeight: 340, idealHeight: 480)
                    #endif
            }
    }
}

private struct ReleaseHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var releases: [AppReleaseHistoryPage.Entry] = []
    @State private var nextPage = 1
    @State private var hasMore = true
    @State private var failed = false
    @State private var loading = false

    let includeBeta: Bool
    private let installed = Bundle.main.infoDictionary.flatMap(AppVersion.packaged)?.description

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Version History").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(releases) { release in
                        row(release)
                        Divider()
                    }
                    if failed {
                        VStack(spacing: 8) {
                            Text("Couldn’t load version history.")
                            Button("Retry") { Task { await load() } }
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    } else if hasMore {
                        ProgressView("Loading Releases")
                            .frame(maxWidth: .infinity)
                            .padding()
                            .task(id: nextPage) { await load() }
                    } else if releases.isEmpty {
                        ContentUnavailableView("No Releases Yet", systemImage: "clock.arrow.circlepath")
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func row(_ release: AppReleaseHistoryPage.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: release.version.description)
                    .font(.headline.monospacedDigit())
                if let date = release.date { Text(date, format: .dateTime.year().month().day()).font(.caption) }
            }
            if installed == release.version.description {
                Text("Installed Version").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Link("Release Notes", destination: release.notesURL)
                .accessibilityHint(Text(verbatim: release.version.description))
        }
        .padding(.vertical, 12)
    }

    @MainActor private func load() async {
        guard hasMore, !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        #if os(iOS)
        let mobile = true
        #else
        let mobile = false
        #endif
        do {
            var page = nextPage
            repeat {
                let result = try await AppUpdateRelease.history(page: page, mobile: mobile, includeBeta: includeBeta)
                try Task.checkCancellation()
                let seen = Set(releases.map(\.id))
                let added = result.entries.filter { !seen.contains($0.id) }
                releases.append(contentsOf: added)
                hasMore = result.hasMore
                page += 1
                if !added.isEmpty { break }
            } while hasMore
            nextPage = page
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
