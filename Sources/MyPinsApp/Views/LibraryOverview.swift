// SPDX-License-Identifier: AGPL-3.0-or-later

import MyPinsCore
import SwiftUI

struct LibraryOverview: View {
    @ObservedObject var store: ClipStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onSelect: (Clip) -> Void

    @State private var visiblePin: Clip.ID?

    private var currentIndex: Int {
        store.recentClips.firstIndex { $0.id == visiblePin } ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = store.vaultStatus {
                HStack(spacing: 12) {
                    Label("\(status.clipCount) \(status.clipCount == 1 ? "pin" : "pins")", systemImage: "pin")
                        .foregroundStyle(.primary)
                    Divider()
                    Label(vaultName(status.locationKind),
                          systemImage: status.locationKind == .iCloudDrive ? "icloud" : "lock.shield")
                    Spacer()
                    if let date = store.recentClips.first?.savedAt {
                        Label {
                            Text("Last saved \(date, format: .dateTime.month(.abbreviated).day().year())")
                        } icon: {
                            Image(systemName: "clock")
                        }
                        .lineLimit(1)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(height: 38)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
            }

            if !store.recentClips.isEmpty {
                HStack {
                    Text("Recently Saved")
                        .font(.headline)
                    Spacer()
                    carouselButton("Previous pin", icon: "chevron.left", offset: -1)
                    carouselButton("Next pin", icon: "chevron.right", offset: 1)
                }

                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(store.recentClips) { clip in
                            card(for: clip)
                                .id(clip.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, 4)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $visiblePin, anchor: .leading)
                .scrollIndicators(.hidden)
            }
        }
        .onChange(of: store.recentClips.first?.id) { old, new in
            if visiblePin == old { visiblePin = new }
        }
    }

    private func carouselButton(_ title: String, icon: String, offset: Int) -> some View {
        let index = currentIndex + offset
        return Button {
            guard store.recentClips.indices.contains(index) else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                visiblePin = store.recentClips[index].id
            }
        } label: {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
        }
        .controlSize(.small)
        .help(title)
        .disabled(!store.recentClips.indices.contains(index))
    }

    private func card(for clip: Clip) -> some View {
        Button {
            onSelect(clip)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    Color.accentColor.opacity(0.08)
                    if let image = clip.media.first(where: { $0.kind == .image }) {
                        VaultMediaPreviewView(store: store, media: image, displayMode: .fill, showVideoControls: false)
                    } else {
                        Image(systemName: thumbnailSymbol(for: clip))
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 164, height: 80)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .allowsHitTesting(false)

                Text(clip.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(clip.uploaderHandle ?? clip.platform)
                        .lineLimit(1)
                    Spacer()
                    if clip.isFavorite {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel("Favorite")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(width: 164, alignment: .leading)
            .padding(8)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(clip.displayTitle)
        .pinFolderMenu(clip: clip, store: store)
    }

    private func thumbnailSymbol(for clip: Clip) -> String {
        if clip.hasVideo { return "play.rectangle" }
        if clip.url == Clip.clipboardTextURL { return "text.alignleft" }
        if clip.url == Clip.clipboardFileURL { return "doc" }
        return "link"
    }

    private func vaultName(_ location: VaultLocationKind) -> String {
        switch location {
        case .iCloudDrive: "iCloud Drive"
        case .customFolder: "Custom vault"
        case .localFallback: "On this Mac"
        }
    }
}
