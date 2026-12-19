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
                .onOpenURL { url in Task { await library.receive(url) } }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { Task { await library.receive(url) } }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await library.restore()
                    while !Task.isCancelled {
                        await library.refresh()
                        do { try await Task.sleep(for: .seconds(15)) }
                        catch { return }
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

    var body: some View {
        NavigationStack {
            Group {
                if let store = library.store {
                    MobilePinsView(library: library, store: store, chooseFolder: { choosingFolder = true })
                        .id(ObjectIdentifier(store))
                } else if library.error != nil {
                    ContentUnavailableView {
                        Label("Library Unavailable", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Retry Local Library") { Task { await library.useLocal() } }
                        Button("Choose iCloud Folder") { choosingFolder = true }
                    }
                } else {
                    ProgressView("Opening library…")
                }
            }
            .navigationTitle("myPins")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Library Storage", systemImage: library.isLocal ? "internaldrive" : "icloud") { showingSync = true }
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
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    pickerError = nil
                    Task { await library.connect(to: url) }
                case .failure(let error):
                    pickerError = error.localizedDescription
                }
            }
            .sheet(isPresented: $showingSync) {
                NavigationStack {
                    Form {
                        Section("Library") {
                            if let vault = library.store?.vaultStatus {
                                LabeledContent("Location", value: library.isLocal ? "On This Device" : vault.vaultURL.lastPathComponent)
                                if let date = vault.lastSyncedAt {
                                    LabeledContent("Last refreshed") { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                                }
                            }
                            if library.isLocal {
                                Text("Your pins are saved on this device. To use an existing Mac library directly, select iCloud Drive → myPins and use the setup code from myPins on your Mac.")
                            }
                            Button("Choose iCloud Folder", systemImage: "folder") {
                                showingSync = false
                                choosingFolder = true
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
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingSync = false }
                        }
                    }
                }
            }
        }
    }
}
