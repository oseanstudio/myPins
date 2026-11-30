// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct MenuBarRootView: View {
    @ObservedObject var store: ClipStore
    @ObservedObject var clipboard: ClipboardMonitor
    let onClosePopover: () -> Void

    @State private var urlInput: String = ""
    @State private var manualHandleInput: String = ""
    @State private var tagsInput: String = ""
    @State private var notesInput: String = ""
    @State private var attachClipboardImage: Bool = false
    @State private var showCaptureOptions: Bool = false

    @State private var selectedClip: Clip?
    @State private var showSettings: Bool = false
    @State private var debouncePreviewTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if !store.isUnlocked {
                UnlockVaultView(store: store)
            } else if showSettings {
                SettingsView(store: store, onDone: { showSettings = false })
            } else if let clip = selectedClip {
                ClipDetailView(
                    store: store,
                    clip: clip,
                    onBack: { selectedClip = nil },
                    onFilterByHandle: { handle in
                        selectedClip = nil
                        store.searchQuery = handle
                    }
                )
            } else {
                mainFeedView
            }
        }
        .frame(width: 470, height: 650)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            autoPasteFromClipboardIfNeeded()
        }
        .onChange(of: clipboard.openSequence) { _, _ in
            autoPasteFromClipboardIfNeeded()
        }
        .onChange(of: urlInput) { _, newValue in
            schedulePreviewFetch(for: newValue)
        }
        .onChange(of: store.searchQuery) { _, _ in
            Task { try? await store.reloadSearchResults() }
        }
        .onChange(of: store.selectedFilter) { _, _ in
            Task { try? await store.reloadSearchResults() }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "pin.fill")
                .foregroundStyle(.tint)
            Text("myPins")
                .font(.headline)

            if let status = store.vaultStatus {
                Label(
                    status.locationKind == .iCloudDrive ? "iCloud E2EE" : "Vault E2EE",
                    systemImage: "lock.shield.fill"
                )
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(status.locationKind == .iCloudDrive ? Color.green.opacity(0.16) : Color.secondary.opacity(0.15))
                .foregroundStyle(status.locationKind == .iCloudDrive ? .green : .secondary)
                .clipShape(Capsule())
                .help(status.vaultURL.path)
            }

            Spacer()

            Button {
                Task { await store.refreshStateFromVault() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.plain)
            .help("Sync & rescan vault")

            Button {
                showSettings.toggle()
            } label: {
                Image(systemName: showSettings ? "xmark.circle.fill" : "gearshape")
            }
            .buttonStyle(.plain)
            .help("Vault & E2EE settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var mainFeedView: some View {
        VStack(spacing: 0) {
            quickCaptureSection
            Divider()
            searchAndFilterSection
            Divider()
            clipsFeedSection
        }
    }

    private var quickCaptureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Paste post, GIF, video, or image URL…", text: $urlInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveCurrentPin() }

                if !urlInput.isEmpty {
                    Button {
                        clearDraftInputs()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear input & preview")
                }

                Button {
                    saveCurrentPin()
                } label: {
                    if store.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 56)
                    } else {
                        Text("Save")
                            .frame(width: 56)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isBusy || (urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !clipboard.hasImage))

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showCaptureOptions.toggle()
                    }
                } label: {
                    Image(systemName: showCaptureOptions ? "chevron.up" : "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .help("@username override, tags & notes")
            }

            // Live Save Preview Card (shows media + @username before saving!)
            if store.isPreviewLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading post preview, @username & media…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let preview = store.activePreview {
                LiveSavePreviewCard(
                    store: store,
                    preview: preview,
                    clipboardImageData: attachClipboardImage ? clipboard.imagePNGData : nil,
                    onSave: { saveCurrentPin() },
                    onDismiss: { clearDraftInputs() }
                )
            } else if clipboard.hasImage, urlInput.isEmpty {
                HStack(spacing: 8) {
                    if let data = clipboard.imagePNGData, let img = NSImage(data: data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clipboard Image Ready")
                            .font(.caption.weight(.semibold))
                        Text("Click Save to encrypt & pin this image.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Save Image") {
                        attachClipboardImage = true
                        saveCurrentPin()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if showCaptureOptions {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("@username (optional override)", text: $manualHandleInput)
                            .textFieldStyle(.roundedBorder)
                        TextField("tags, comma-separated", text: $tagsInput)
                            .textFieldStyle(.roundedBorder)
                    }
                    TextField("Notes (optional)", text: $notesInput)
                        .textFieldStyle(.roundedBorder)

                    if clipboard.hasImage {
                        Toggle("Also attach image currently on clipboard", isOn: $attachClipboardImage)
                            .font(.caption)
                            .toggleStyle(.checkbox)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.caption)
            }

            if let statusMessage = store.statusMessage {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let error = store.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(10)
    }

    private var searchAndFilterSection: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search @username, post text, links, tags…", text: $store.searchQuery)
                    .textFieldStyle(.plain)
                if !store.searchQuery.isEmpty {
                    Button {
                        store.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 6) {
                ForEach(ClipFilter.allCases) { filter in
                    Button {
                        store.selectedFilter = filter
                    } label: {
                        Text(filter.rawValue)
                            .font(.caption.weight(store.selectedFilter == filter ? .semibold : .regular))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(store.selectedFilter == filter ? Color.accentColor.opacity(0.2) : Color.clear)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()

                if store.sortMode == .relevance {
                    Label(SortMode.relevance.rawValue, systemImage: SortMode.relevance.systemImage)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .help("Search results are ordered by relevance.")
                } else {
                    browseSortMenu
                }

                Text("\(store.clips.count) pins")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var browseSortMenu: some View {
        Menu {
            Picker("Browse order", selection: Binding(
                get: { store.preferences.sortMode },
                set: { store.setSortMode($0) }
            )) {
                ForEach(SortMode.browseModes) { mode in
                    Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                }
            }
        } label: {
            Label(store.preferences.sortMode.rawValue, systemImage: store.preferences.sortMode.systemImage)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Browse order")
    }

    private var clipsFeedSection: some View {
        Group {
            if store.clips.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(store.searchQuery.isEmpty ? "No pins saved yet" : "No matching pins")
                        .font(.subheadline.weight(.medium))
                    Text("Copy any post, GIF, video, or image link and open myPins (`⌘⇧P`) to preview and save it encrypted to iCloud.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.clips) { clip in
                            ClipRowView(
                                store: store,
                                clip: clip,
                                onSelect: { selectedClip = clip },
                                onFilterByHandle: { handle in store.searchQuery = handle }
                            )
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func autoPasteFromClipboardIfNeeded() {
        let isNewClipboard = clipboard.consumeClipboardChangeIfNew()
        if let detected = clipboard.detectedURL {
            if urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isNewClipboard {
                if urlInput != detected {
                    urlInput = detected
                } else if store.activePreview == nil && !store.isPreviewLoading {
                    store.loadPreview(for: detected)
                }
            }
        }
    }

    private func schedulePreviewFetch(for raw: String) {
        debouncePreviewTask?.cancel()
        store.clearPreview()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, PostExtractor.normalizeInputURL(trimmed) != nil else { return }
        debouncePreviewTask = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, !store.isBusy else { return }
            store.loadPreview(for: trimmed)
        }
    }

    private func clearDraftInputs() {
        debouncePreviewTask?.cancel()
        urlInput = ""
        manualHandleInput = ""
        tagsInput = ""
        notesInput = ""
        attachClipboardImage = false
        store.clearPreview()
    }

    private func saveCurrentPin() {
        let raw = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = raw.isEmpty ? "https://clipboard.local/image" : raw
        let parsedTags = tagsInput
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let imageData = (attachClipboardImage || raw.isEmpty) ? clipboard.imagePNGData : nil

        Task {
            if await store.savePost(
                rawURL: effectiveURL,
                manualHandle: manualHandleInput.isEmpty ? nil : manualHandleInput,
                tags: parsedTags,
                notes: notesInput,
                attachedImageData: imageData
            ) != nil {
                clearDraftInputs()
            }
        }
    }
}

private struct LiveSavePreviewCard: View {
    @ObservedObject var store: ClipStore
    let preview: LivePostPreview
    let clipboardImageData: Data?
    let onSave: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !preview.media.isEmpty {
                if preview.media.count == 1, let first = preview.media.first {
                    RawMediaPreviewView(
                        store: store,
                        data: first.data,
                        mimeType: first.mimeType,
                        kind: first.kind,
                        cacheKey: "preview-\(first.id.uuidString)",
                        displayMode: .fill,
                        showVideoControls: false
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(preview.media.prefix(6)) { item in
                                RawMediaPreviewView(
                                    store: store,
                                    data: item.data,
                                    mimeType: item.mimeType,
                                    kind: item.kind,
                                    cacheKey: "preview-\(item.id.uuidString)",
                                    displayMode: .fill,
                                    showVideoControls: false
                                )
                                .frame(width: 170, height: 130)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            } else if let clipboardImageData, let img = NSImage(data: clipboardImageData) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 130)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 6) {
                if let handle = preview.draft.uploaderHandle {
                    Text(handle)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                }
                Text(preview.draft.platform)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !preview.media.isEmpty {
                    Text("• \(preview.media.count) media ready")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("Dismiss", action: onDismiss)
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Button("Save Pin", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            let summary = preview.draft.title.isEmpty ? preview.draft.postText : preview.draft.title
            if !summary.isEmpty {
                Text(summary)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
            }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
