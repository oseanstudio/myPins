// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct ClipRowView: View {
    @ObservedObject var store: ClipStore
    let clip: Clip
    let isCompact: Bool
    @AppStorage("openOnClick") private var singleClick = true
    let onSelect: () -> Void
    let onFilterByHandle: (String) -> Void

    var body: some View {
        Group {
            if isCompact {
                HStack(spacing: 10) {
                    if !clip.media.isEmpty {
                        mediaSection
                            .frame(width: 86, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Image(systemName: clip.url == Clip.clipboardTextURL ? "text.alignleft" : "link")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                    }
                    pinMetadata
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if !clip.media.isEmpty {
                        mediaSection
                    }
                    pinMetadata
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                        .padding(.top, clip.media.isEmpty ? 10 : 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: isCompact ? 8 : 12))
        .contentShape(Rectangle())
        .onTapGesture(count: singleClick ? 1 : 2, perform: onSelect)
        .pinFolderMenu(clip: clip, store: store)
    }

    private var pinMetadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(clip.displayTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(isCompact ? 2 : (clip.media.isEmpty ? 3 : 1))

            HStack(spacing: 6) {
                if let handle = clip.uploaderHandle {
                    Button {
                        onFilterByHandle(handle)
                    } label: {
                        Text(handle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Filter pins by \(handle)")
                }

                Text(clip.platform)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if clip.media.count > 1 {
                    Label("\(clip.media.count)", systemImage: "square.stack")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                Text(clip.savedAt, format: .dateTime.month(.abbreviated).day().year())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                FolderButton(folders: store.folders, current: clip.folder, compact: true) { folder in
                    Task { await store.moveClip(clip, toFolder: folder) }
                }
                Button {
                    Task { await store.toggleFavorite(clip) }
                } label: {
                    Image(systemName: clip.isFavorite ? "heart.fill" : "heart")
                        .font(.caption)
                        .foregroundStyle(clip.isFavorite ? .red : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LocalizedStringKey(clip.isFavorite ? "Remove from favorites" : "Add to favorites"))
            }

            if let folder = clip.folder {
                Label(folder, systemImage: "folder")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !isCompact, clip.media.isEmpty, !clip.postText.isEmpty, clip.postText != clip.displayTitle {
                Text(clip.postText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if !isCompact, !clip.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(clip.tags.prefix(5), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var mediaSection: some View {
        if clip.media.count == 1, let first = clip.media.first {
            VaultMediaPreviewView(
                store: store,
                media: first,
                displayMode: .fill,
                showVideoControls: false
            )
            .frame(maxWidth: .infinity)
            .frame(height: isCompact ? 54 : 166)
            .clipped()
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(clip.media.prefix(6)) { item in
                        VaultMediaPreviewView(
                            store: store,
                            media: item,
                            displayMode: .fill,
                            showVideoControls: false
                        )
                        .frame(width: isCompact ? 82 : 192, height: isCompact ? 54 : 150)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.horizontal, isCompact ? 0 : 8)
                .padding(.top, isCompact ? 0 : 8)
            }
        }
    }
}
