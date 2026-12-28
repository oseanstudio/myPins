// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import ImageIO
import CoreImage
import UniformTypeIdentifiers

enum SelectionTint: String, CaseIterable {
    case system, orange, blue, purple, pink, green, gray
    var color: Color {
        switch self {
        case .system: .accentColor
        case .orange: .orange
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .green: .green
        case .gray: Color(white: 0.76)
        }
    }
}

struct OpenBehaviorPicker: View {
    @AppStorage("openOnClick") private var enabled = true
    var body: some View { Toggle("One-Click Open", isOn: $enabled) }
}


public struct SettingSearch {
    let words: [Substring]
    public init(_ text: String = "") { words = text.split(whereSeparator: { $0.isWhitespace }) }
    public var isEmpty: Bool { words.isEmpty }
    public func matches(_ title: String, _ synonyms: String = "") -> Bool {
        guard !words.isEmpty else { return true }
        let terms = title + " " + AppLanguage.text(title) + " " + synonyms
        return words.allSatisfy { terms.localizedCaseInsensitiveContains(String($0)) }
    }
}

public struct LibrarySettingResults: View {
    @ObservedObject var store: ClipStore
    let search: SettingSearch
    public init(store: ClipStore, search: SettingSearch) {
        self.store = store
        self.search = search
    }
    public var body: some View {
        Group {
            #if os(macOS)
            PlaybackOptions(search: search)
            #endif
            MediaAppearance(search: search)
            GalleryOptions(search: search)
            RuleFields(search: search)
        }
        .defaultAppStorage(store.appearance)
        .id(ObjectIdentifier(store.appearance))
    }
}

struct PlaybackOptions: View {
    var search = SettingSearch()
    @AppStorage("previewOnHover") private var previews = true
    @AppStorage("previewAlways") private var always = false
    @AppStorage("previewScrubOnHover") private var scrubOnHover = true
    @AppStorage("previewSound") private var sound = false
    @AppStorage("hideIdleVideoTools") private var hideIdleTools = false
    var body: some View {
        if search.matches("One-Click Open", "single double click") {
            OpenBehaviorPicker()
        }
        if search.matches("Play Videos and GIFs on Hover", "autoplay preview") {
            Toggle("Play Videos and GIFs on Hover", isOn: $previews).disabled(always)
        }
        if search.matches("Always Play Videos and GIFs", "autoplay preview") {
            Toggle("Always Play Videos and GIFs", isOn: $always)
        }
        #if os(macOS)
        if search.matches("Scrub Videos and GIFs on Hover", "pointer seek frames") {
            Toggle("Scrub Videos and GIFs on Hover", isOn: $scrubOnHover).disabled(!previews && !always)
        }
        #endif
        if search.matches("Hide Video Tools When Idle", "controls playback pointer") {
            Toggle("Hide Video Tools When Idle", isOn: $hideIdleTools)
        }
        if search.matches("Sound on Hover", "audio volume mute") {
            Toggle("Sound on Hover", isOn: $sound).disabled(!previews && !always)
        }
    }
}

struct GalleryOptions: View {
    var search = SettingSearch()
    @AppStorage("showSiteIcons") private var icons = true
    @AppStorage("galleryCaptions") private var captions = true
    @AppStorage("galleryDetail") private var detail: CaptionDetail = .none
    @AppStorage("galleryGap") private var gap = 10.0
    @AppStorage("galleryRadius") private var radius = 10.0
    @AppStorage("gallerySurface") private var surface = 0
    @AppStorage("libraryTheme") private var theme = 0
    @AppStorage("keepCollectionView") private var keep = true
    @AppStorage("rememberGalleryPosition") private var rememberPosition = true
    #if os(macOS)
    @AppStorage("showOpenPinInfo") private var openPinInfo = false
    #endif
    var body: some View {
        #if os(iOS)
        if search.matches("Website Icons", "favicon site link") {
            Toggle("Website Icons", isOn: $icons)
        }
        #endif
        if search.matches("Show Captions", "caption detail labels title filename") {
            Toggle("Show Captions", isOn: $captions)
            if captions {
                Picker("Caption Detail", selection: $detail) {
                    ForEach(CaptionDetail.allCases, id: \.self) { value in Text(LocalizedStringKey(value.rawValue)).tag(value) }
                }
            }
        }
        if search.matches("Spacing", "gap padding grid") {
            Picker("Spacing", selection: $gap) {
                ForEach([0.0,4,8,10,14,18,24,32,48,64,80,96], id: \.self) { Text("\(Int($0)) pt").tag($0) }
            }
        }
        if search.matches("Corners", "radius rounded grid") {
            Picker("Corners", selection: $radius) {
                ForEach([0.0,6,10,18], id: \.self) { Text("\(Int($0)) pt").tag($0) }
            }
        }
        if search.matches("Library Appearance", "theme light dark system") {
            Picker("Library Appearance", selection: $theme) {
                Text("System").tag(0); Text("Light").tag(1); Text("Dark").tag(2)
            }
        }
        if search.matches("Background", "surface light dark system") {
            Picker("Background", selection: $surface) {
                Text("System").tag(0); Text("Light").tag(1); Text("Dark").tag(2)
            }
        }
        #if os(macOS)
        if search.matches("Show Info on Open", "details inspector sidebar pin expanded") {
            Toggle("Show Info on Open", isOn: $openPinInfo)
        }
        #endif
        if search.matches("Remember Scroll Position", "gallery scroll location collection") {
            Toggle("Remember Scroll Position", isOn: $rememberPosition)
        }
        if search.matches("Keep View When Switching Collections", "remember folder layout") {
            Toggle("Keep View When Switching Collections", isOn: $keep)
        }
    }
}

struct MediaAppearance: View {
    var search = SettingSearch()
    @AppStorage("pictureOpenMode") private var zoom = PictureMode.fit
    @AppStorage("sidebarIncludesSources") private var sources = true
    @AppStorage("sidebarIncludesCollections") private var collections = true
    @AppStorage("sidebarIncludesTags") private var tags = true
    @AppStorage("selectionTint") private var tint = SelectionTint.system
    @AppStorage("rawDevelop") private var develop = false
    var body: some View {
        if search.matches("Zoom on Open", "fit fill original 100%") {
            Picker("Zoom on Open", selection: $zoom) {
                ForEach(PictureMode.allCases, id: \.self) { option in
                    Text(verbatim: option == .original ? option.rawValue : AppLanguage.text(option.rawValue)).tag(option)
                }
            }.pickerStyle(.menu)
        }
        if search.matches("Selection Color", "tint gray highlight") {
            Picker("Selection Color", selection: $tint) {
                ForEach(SelectionTint.allCases, id: \.self) { item in
                    Label(LocalizedStringKey(item.rawValue.capitalized), systemImage: "circle.fill")
                        .foregroundStyle(item.color).tag(item)
                }
            }.pickerStyle(.menu)
        }
        if search.matches("RAW Photos", "as shot develop camera") {
            Picker("RAW Photos", selection: $develop) {
                Text("As Shot").tag(false)
                Text("Develop RAW").tag(true)
            }.pickerStyle(.menu)
        }
        if search.matches("Show Sources", "sidebar hide") {
            Toggle("Show Sources", isOn: $sources)
        }
        if search.matches("Show Tags", "sidebar hide") {
            Toggle("Show Tags", isOn: $tags)
        }
        if search.matches("Show Collections", "sidebar hide folders") {
            Toggle("Show Collections", isOn: $collections)
        }
    }
}

enum PhotoRaster {
    static func render(_ source: CGImageSource, bytes: Data, size: Int, develop: Bool) -> CGImage? {
        let raw = CGImageSourceGetType(source).flatMap { UTType($0 as String) }?.conforms(to: .rawImage) == true
        if raw && develop, let filter = CIRAWFilter(imageData: bytes, identifierHint: nil) {
            let length = max(filter.nativeSize.width, filter.nativeSize.height)
            if length > 0 {
                filter.scaleFactor = Float(min(1, CGFloat(size) / length))
                if let output = filter.outputImage, output.extent.width > 0, output.extent.height > 0,
                   max(output.extent.width, output.extent.height) <= CGFloat(size + 8),
                   let result = context.createCGImage(output, from: output.extent) { return result }
            }
        }
        let key = raw && !develop ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            key: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size, kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
}
