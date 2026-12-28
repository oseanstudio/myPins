// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Appearance is local to this device. Defaults never contain the library path.
enum LibraryAppearance {
    static let keys = ["previewOnHover", "previewAlways", "previewScrubOnHover", "previewSound", "hideIdleVideoTools", "linkAppearance", "linkSiteBadge",
                       "galleryMode", "keepCollectionView", "rememberGalleryPosition", "gallerySize", "galleryCaptions", "galleryDetail", "galleryGap", "galleryRadius",
                       "pictureOpenMode", "sidebarIncludesSources", "sidebarIncludesCollections", "sidebarIncludesTags", "sidebarTags", "openOnClick", "selectionTint", "rawDevelop", "libraryTheme", "readFinderTags", "gallerySurface", "mobileGalleryMode", "mobileThumbnailSize", "mobileCanvas",
                       "showCollectionBar", "showLibraryOverview", "showOpenPinInfo", "inkColor", "inkWidth", "drawWithFinger"]

    static func name(for url: URL) -> String {
        "org.mypins.library." + VaultCrypto.sha256Hex(Data(url.standardizedFileURL.path.utf8))
    }

    static func open(_ url: URL, legacy: UserDefaults = .standard, sort: SortMode) -> UserDefaults {
        guard let defaults = UserDefaults(suiteName: name(for: url)) else { return legacy }
        if defaults.object(forKey: "appearanceVersion") == nil {
            for key in keys {
                if let value = legacy.object(forKey: key) { defaults.set(value, forKey: key) }
            }
            defaults.set(sort.rawValue, forKey: "browseSort")
            defaults.set(1, forKey: "appearanceVersion")
        }
        return defaults
    }
}

private struct LibraryTheme: ViewModifier {
    @AppStorage("libraryTheme") private var theme = 0

    func body(content: Content) -> some View {
        content.preferredColorScheme(theme == 1 ? .light : theme == 2 ? .dark : nil)
    }
}

private struct AppearanceScope: ViewModifier {
    @ObservedObject var store: ClipStore
    func body(content: Content) -> some View {
        content.modifier(LibraryTheme()).defaultAppStorage(store.appearance)
            .id(ObjectIdentifier(store.appearance))
    }
}

public extension View {
    func libraryAppearance(_ store: ClipStore) -> some View {
        modifier(AppearanceScope(store: store))
    }
}
#if os(macOS)
public extension ClipStore {
    func toggleOpenPinInfo() {
        appearance.set(!appearance.bool(forKey: "showOpenPinInfo"), forKey: "showOpenPinInfo")
    }
}
#endif
