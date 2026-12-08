// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct PinsRootView: View {
    enum Presentation {
        case popover
        case window
    }

    @ObservedObject var store: ClipStore
    @ObservedObject var draft: PinCaptureDraft
    @EnvironmentObject private var updater: AppUpdater
    let presentation: Presentation
    var onOpenMainWindow: (() -> Void)? = nil

    @State private var selectedClip: Clip?
    @State private var showSettings: Bool = false
    @State private var isDropTargeted = false

    private var isCompact: Bool { presentation == .popover }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if showSettings {
                SettingsView(store: store, onDone: { showSettings = false })
            } else if store.vaultStatus == nil && store.lastError == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !store.isUnlocked {
                UnlockVaultView(store: store)
            } else if let clip = selectedClip {
                ClipDetailView(
                    store: store,
                    clip: clip,
                    onBack: { selectedClip = nil },
                    onFilterByHandle: { handle in
                        selectedClip = nil
                        updateSearchQuery(handle)
                    }
                )
            } else {
                mainFeedView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .dropDestination(for: PastedPinContent.self) { items, _ in
            guard store.isUnlocked, !showSettings, draft.drop(items) else { return false }
            selectedClip = nil
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted && store.isUnlocked && !showSettings
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: store.vaultStatus?.vaultURL) { _, _ in selectedClip = nil }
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

            if let update = updater.available, !showSettings {
                Button {
                    showSettings = true
                } label: {
                    Label("myPins \(update.version) available", systemImage: "arrow.down.circle.fill")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .help("myPins \(update.version) available")
            }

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
            .help("myPins Settings")

            if let onOpenMainWindow {
                Button(action: onOpenMainWindow) {
                    Label("Open myPins window", systemImage: "arrow.up.right.square")
                        .labelStyle(.iconOnly)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Open myPins window")
            }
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
                TextField("Paste or drop a link or image…", text: $draft.url)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { draft.save() }

                if !draft.url.isEmpty {
                    Button {
                        draft.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear input & preview")
                }

                PasteButton(payloadType: PastedPinContent.self) { items in
                    draft.paste(items)
                }
                .labelStyle(.iconOnly)
                .help("Paste a link or image")

                Button {
                    draft.save()
                } label: {
                    if draft.isSaving || store.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 56)
                    } else {
                        Text("Save")
                            .frame(width: 56)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!draft.canSave)

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        draft.showOptions.toggle()
                    }
                } label: {
                    Image(systemName: draft.showOptions ? "chevron.up" : "slider.horizontal.3")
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
                    isCompact: isCompact,
                    clipboardImageData: draft.attachPastedImage ? draft.pastedImageData : nil,
                    onSave: { draft.save() },
                    onDismiss: { draft.clear() }
                )
            } else if let data = draft.pastedImageData, draft.url.isEmpty {
                HStack(spacing: 8) {
                    if let img = NSImage(data: data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Image Ready")
                            .font(.caption.weight(.semibold))
                        Text("Click Save Image to capture it.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { draft.removePastedImage() }
                        .controlSize(.small)
                    Button("Save Image") {
                        draft.save()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if draft.pastedImageData != nil && !draft.url.isEmpty {
                HStack {
                    Toggle("Attach image", isOn: $draft.attachPastedImage)
                        .toggleStyle(.checkbox)
                    Spacer()
                    Button("Remove Image") { draft.removePastedImage() }
                        .controlSize(.small)
                }
                .font(.caption)
            }

            if let feedback = draft.pasteFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if draft.showOptions {
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("@username (optional override)", text: $draft.handle)
                            .textFieldStyle(.roundedBorder)
                        TextField("tags, comma-separated", text: $draft.tags)
                            .textFieldStyle(.roundedBorder)
                    }
                    TextField("Notes (optional)", text: $draft.notes)
                        .textFieldStyle(.roundedBorder)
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
            } else if draft.isSaving {
                Text("Saving pin…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = store.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .disabled(store.isBusy || draft.isSaving)
    }

    private var searchAndFilterSection: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    "Search @username, post text, links, tags…",
                    text: Binding(get: { store.searchQuery }, set: { updateSearchQuery($0) })
                )
                .textFieldStyle(.plain)
                if !store.searchQuery.isEmpty {
                    Button {
                        updateSearchQuery("")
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
                        if store.selectedFilter != filter {
                            store.selectedFilter = filter
                            reloadSearchResults()
                        }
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
                    if store.searchQuery.isEmpty {
                        Text("Drop or paste a link or image.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        if store.vaultStatus?.locationKind == .localFallback {
                            Button("Looking for pins in iCloud Drive?") { showSettings = true }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if isCompact {
                        LazyVStack(spacing: 6) {
                            clipCards
                        }
                        .padding(8)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12, alignment: .top)], spacing: 12) {
                            clipCards
                        }
                        .padding(12)
                    }
                }
            }
        }
    }

    private var clipCards: some View {
        ForEach(store.clips) { clip in
            ClipRowView(
                store: store,
                clip: clip,
                isCompact: isCompact,
                onSelect: { selectedClip = clip },
                onFilterByHandle: { updateSearchQuery($0) }
            )
        }
    }

    private func updateSearchQuery(_ query: String) {
        guard store.searchQuery != query else { return }
        store.searchQuery = query
        reloadSearchResults()
    }

    private func reloadSearchResults() {
        Task { try? await store.reloadSearchResults() }
    }
}

private struct LiveSavePreviewCard: View {
    @ObservedObject var store: ClipStore
    let preview: LivePostPreview
    let isCompact: Bool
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
                    .frame(height: isCompact ? 84 : 150)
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
                                .frame(width: isCompact ? 104 : 170, height: isCompact ? 76 : 130)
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
                .frame(height: isCompact ? 84 : 130)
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
