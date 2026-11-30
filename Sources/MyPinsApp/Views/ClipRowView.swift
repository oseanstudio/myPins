// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import MyPinsCore
import SwiftUI

struct ClipRowView: View {
    @ObservedObject var store: ClipStore
    let clip: Clip
    let onSelect: () -> Void
    let onFilterByHandle: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Media-first hero preview
            if !clip.media.isEmpty {
                mediaHeroSection
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    if let handle = clip.uploaderHandle {
                        Button {
                            onFilterByHandle(handle)
                        } label: {
                            Text(handle)
                                .font(.caption.weight(.semibold))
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

                    Spacer()

                    if clip.media.count > 1 {
                        Label("\(clip.media.count)", systemImage: "square.stack")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Text(clip.savedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Button {
                        Task { await store.toggleFavorite(clip) }
                    } label: {
                        Image(systemName: clip.isFavorite ? "heart.fill" : "heart")
                            .font(.caption)
                            .foregroundStyle(clip.isFavorite ? .red : .secondary)
                    }
                    .buttonStyle(.plain)
                }

                Text(clip.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(clip.media.isEmpty ? 3 : 1)

                if clip.media.isEmpty, !clip.postText.isEmpty, clip.postText != clip.displayTitle {
                    Text(clip.postText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if !clip.tags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(clip.tags.prefix(5), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .padding(.top, clip.media.isEmpty ? 10 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    @ViewBuilder
    private var mediaHeroSection: some View {
        if clip.media.count == 1, let first = clip.media.first {
            VaultMediaPreviewView(
                store: store,
                media: first,
                displayMode: .fill,
                showVideoControls: false
            )
            .frame(maxWidth: .infinity)
            .frame(height: 195)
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
                        .frame(width: 220, height: 175)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 8)
            }
        }
    }
}
