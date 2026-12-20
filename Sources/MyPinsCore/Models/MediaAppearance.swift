// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import ImageIO
import CoreImage
import UniformTypeIdentifiers

enum SelectionTint: String, CaseIterable {
    case system, orange, blue, purple, pink, green
    var color: Color {
        switch self {
        case .system: .accentColor
        case .orange: .orange
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .green: .green
        }
    }
}

struct OpenBehaviorPicker: View {
    @AppStorage("openOnClick") private var enabled = true
    var body: some View { Toggle("One-Click Open", isOn: $enabled) }
}

struct MediaAppearance: View {
    @AppStorage("pictureOpenMode") private var zoom = PictureMode.fit
    @AppStorage("sidebarIncludesSources") private var sources = true
    @AppStorage("sidebarIncludesCollections") private var collections = true
    @AppStorage("selectionTint") private var tint = SelectionTint.system
    @AppStorage("rawDevelop") private var develop = false
    var body: some View {
        Picker("Zoom on Open", selection: $zoom) {
            ForEach(PictureMode.allCases, id: \.self) { option in
                Text(verbatim: option == .original ? option.rawValue : AppLanguage.text(option.rawValue)).tag(option)
            }
        }.pickerStyle(.menu)
        Picker("Selection Color", selection: $tint) {
            ForEach(SelectionTint.allCases, id: \.self) { item in
                Label(LocalizedStringKey(item.rawValue.capitalized), systemImage: "circle.fill")
                    .foregroundStyle(item.color).tag(item)
            }
        }.pickerStyle(.menu)
        Picker("RAW Photos", selection: $develop) {
            Text("As Shot").tag(false)
            Text("Develop RAW").tag(true)
        }.pickerStyle(.menu)
        Toggle("Show Sources", isOn: $sources)
        Toggle("Show Collections", isOn: $collections)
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
