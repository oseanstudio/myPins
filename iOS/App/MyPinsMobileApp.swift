// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct MyPinsMobileApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = MobileLibrary()

    var body: some Scene {
        WindowGroup {
            MobileRootView(library: library)
                .interfaceLanguage()
                .onOpenURL { url in Task { await library.receive(url) } }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { Task { await library.receive(url) } }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await library.refresh()
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(library.cloudIdentifier == nil ? 10 : 3)) }
                        catch { return }
                        await library.poll()
                    }
                }
        }
    }
}

private struct MobileRootView: View {
    @ObservedObject var library: MobileLibrary
    @State private var choosingFolder = false
    @State private var showingSync = false
    @State private var pickerError: String?
    @State private var pickAfterSync = false
    @State private var dropping = false
    @State private var remember = false

    private func selectFolder(_ urls: [URL]) {
        choosingFolder = false
        guard urls.count == 1, let url = urls.first, url.isFileURL else {
            pickerError = "Select just the myPins folder. " + VaultFolderChoice.instructions
            return
        }
        pickerError = nil
        Task { await library.connect(to: url) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let store = library.store {
                    MobilePinsView(library: library, store: store, showSync: { showingSync = true }, chooseFolder: { choosingFolder = true })
                        .libraryAppearance(store)
                        .id(ObjectIdentifier(store))
                } else if library.error != nil {
                    ContentUnavailableView {
                        Label("Library Unavailable", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Retry") { Task { await library.restore() } }
                        Button("Use On-Device Library") { Task { await library.useLocal() } }
                        Button("Choose iCloud Folder") { choosingFolder = true }
                    }
                } else {
                    ProgressView("Opening library…")
                }
            }
            .sheet(item: $library.repeatPrompt, onDismiss: { library.resumeAfterDecision() }) { prompt in
                ScrollView {
                VStack(spacing: 14) {
                    Text("Already in Library").font(.headline)
                    Text(verbatim: prompt.title).lineLimit(2).foregroundStyle(.secondary)
                    Toggle("Remember for this type", isOn: $remember)
                    ForEach([DuplicateSession.Response.reuse, .separate, .skip, .skipAll], id: \.self) { response in
                        if response != .skipAll || prompt.multiple {
                            Button { library.respond(response, to: prompt, remember: remember) } label: {
                                Text(LocalizedStringKey(response.rawValue)).frame(maxWidth: .infinity)
                            }.buttonStyle(.bordered)
                        }
                    }
                }.padding()
                }.presentationDetents([.medium, .large]).onAppear { remember = false }
            }
            .alert("Save as", isPresented: Binding(get: { library.decision != nil },
                set: { if !$0 { library.decision = nil } }), presenting: library.decision) { decision in
                ForEach([CaptureMode.media, .link, .both], id: \.self) { option in
                    Button(LocalizedStringKey(option.rawValue)) { library.choose(option, for: decision.id) }
                }
            } message: { decision in Text(verbatim: decision.host) }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if LIVECONTAINER
                if library.store == nil { ToolbarItem(placement: .topBarLeading) { MobileUpdateButton(onlyWhenAvailable: true) } }
                #endif
                if library.store == nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Sync", systemImage: "icloud") { showingSync = true }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let error = pickerError ?? library.error {
                    Label(error, systemImage: "exclamationmark.icloud")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.regularMaterial)
                } else if library.pendingCount > 0 {
                    Label("\(library.pendingCount) waiting to sync", systemImage: "icloud.and.arrow.up")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                        .padding(10)
                        .background(.regularMaterial)
                }
            }
            .overlay {
                if library.isConnecting {
                    ProgressView("Opening iCloud folder…")
                        .padding(20)
                        .background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
            }
            .overlay {
                if dropping {
                    Label("Connect myPins Folder", systemImage: "folder.badge.plus")
                        .padding().background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
            }
            .onDrop(of: [.folder], isTargeted: $dropping) { providers in
                VaultFolderChoice.drop(providers) { data in
                    var stale = false
                    guard let data, let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI],
                                                       bookmarkDataIsStale: &stale) else {
                        pickerError = "Files didn’t grant access to the original folder. Use the cloud button to select it."
                        return
                    }
                    selectFolder([url])
                }
            }
            .background {
                VaultDirectoryPicker(requested: $choosingFolder, selected: selectFolder)
                    .frame(width: 0, height: 0)
            }
            .sheet(isPresented: $showingSync, onDismiss: {
                if pickAfterSync {
                    pickAfterSync = false
                    choosingFolder = true
                }
            }) {
                NavigationStack {
                    Form {
                        Section("Library") {
                            if let vault = library.store?.vaultStatus {
                                LabeledContent("Location", value: library.isLocal ? "On This Device" : vault.vaultURL.lastPathComponent)
                                if let date = vault.lastSyncedAt {
                                    LabeledContent("Last refreshed") { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                                }
                            }
                            if let fingerprint = library.fingerprint {
                                LabeledContent("Device", value: fingerprint)
                                Text("On your Mac, open myPins Settings and click Send Pins to iPhone to copy your pins here.")
                            }
                            if let status = library.offlineStatus { Text(status).foregroundStyle(.secondary) }
                            Button(LocalizedStringKey(library.isLocal ? "Connect iCloud Drive" : "Change Folder"), systemImage: "folder") {
                                pickAfterSync = true
                                showingSync = false
                            }
                            Button("Refresh Library", systemImage: "arrow.clockwise") { Task { await library.refresh() } }
                                .disabled(library.store == nil)
                        }
                        Section("Share to myPins") {
                            Text("In LiveContainer, choose LiveContainer in the Share Sheet and then choose myPins. Shared links and files are saved when myPins opens.")
                        }
                    }
                    .navigationTitle("Sync")
                    .toolbar {
                        #if LIVECONTAINER
                        ToolbarItem(placement: .topBarLeading) { MobileUpdateButton() }
                        #endif
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingSync = false }
                        }
                    }
                }
            }
        }
    }
}
