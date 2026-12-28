// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

public struct ReleaseHistoryButton: View {
    private let includeBeta: Bool
    private let rollbackMinimum: AppVersion?
    private let rollBack: ((AppUpdateRelease) -> Void)?

    public init(includeBeta: Bool = false, rollbackMinimum: AppVersion? = nil,
                onRollback: ((AppUpdateRelease) -> Void)? = nil) {
        self.includeBeta = includeBeta
        self.rollbackMinimum = rollbackMinimum
        self.rollBack = onRollback
    }

    @State private var showing = false

    public var body: some View {
        Button("Version History", systemImage: "clock.arrow.circlepath") { showing = true }
            .sheet(isPresented: $showing) {
                ReleaseHistoryView(includeBeta: includeBeta, rollbackMinimum: rollbackMinimum, rollBack: rollBack)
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
    @State private var expanded: String?
    @State private var rollback: AppUpdateRelease?
    @State private var confirmsRollback = false

    let includeBeta: Bool
    let rollbackMinimum: AppVersion?
    let rollBack: ((AppUpdateRelease) -> Void)?
    private let installed = Bundle.main.infoDictionary.flatMap(AppVersion.packaged)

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
                        if expanded == release.id, let notes = release.notes {
                            let formatted = try? AttributedString(markdown: notes, options: .init(
                                interpretedSyntax: .inlineOnlyPreservingWhitespace
                            ))
                            Text(formatted ?? AttributedString(notes))
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 12)
                                .environment(\.openURL, OpenURLAction { url in
                                    guard url.scheme == "https", url.user == nil, url.password == nil else {
                                        return .discarded
                                    }
                                    return .systemAction
                                })
                        }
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
        .alert("Install Previous Version?", isPresented: $confirmsRollback, presenting: rollback) { release in
            Button("Roll Back") {
                rollBack?(release)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: { release in
            Text("myPins will restart with version \(release.version.description). Your library stays in place.")
        }
    }

    private func row(_ release: AppReleaseHistoryPage.Entry) -> some View {
        HStack {
            if release.notes != nil {
                Button {
                    expanded = expanded == release.id ? nil : release.id
                } label: {
                    HStack {
                        Image(systemName: expanded == release.id ? "chevron.down" : "chevron.right")
                            .font(.caption).foregroundStyle(.secondary)
                        versionLabel(release)
                    }
                }
                .buttonStyle(.plain)
                .help("Release Notes")
            } else {
                versionLabel(release)
            }
            if installed == release.version {
                Text("Installed Version").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Link("Release Notes", destination: release.notesURL)
                .accessibilityHint(Text(verbatim: release.version.description))
            if rollBack != nil, let installed, let rollbackMinimum,
               let candidate = release.rollback(before: installed, minimum: rollbackMinimum) {
                Button("Roll Back", systemImage: "arrow.uturn.backward") {
                    rollback = candidate
                    confirmsRollback = true
                }
                .labelStyle(.iconOnly)
                .help("Roll Back")
                .accessibilityHint(Text(verbatim: release.version.description))
            }
        }
        .padding(.vertical, 12)
    }

    private func versionLabel(_ release: AppReleaseHistoryPage.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: release.version.description).font(.headline.monospacedDigit())
            if let date = release.date { Text(date, format: .dateTime.year().month().day()).font(.caption) }
        }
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
