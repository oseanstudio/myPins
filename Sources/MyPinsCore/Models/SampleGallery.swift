// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import ImageIO

enum SampleGallery: String, CaseIterable {
    case light = "Light and Landscape", print = "Japanese Prints"
    struct Work: Sendable {
        let id: Int
        let path, title, artist: String
        var source: String { "https://www.metmuseum.org/art/collection/search/\(id)" }
        var image: URL { URL(string: "https://images.metmuseum.org/CRDImages/\(path).jpg")! }
        init(_ id: Int, _ path: String, _ title: String, _ artist: String) {
            self.id = id; self.path = path; self.title = title; self.artist = artist
        }
    }
    // The Met Open Access. IDs and public-domain flags checked against the collection API.
    var works: [Work] {
        switch self {
        case .light: [
            Work(436535,"ep/web-large/DP-42549-001","Wheat Field with Cypresses","Vincent van Gogh"),
            Work(437853,"ep/web-large/DP169568","Venice, from the Porch of Madonna della Salute","J. M. W. Turner"),
            Work(437658,"ep/web-large/DP259921","Study for A Sunday on La Grande Jatte","Georges Seurat")
        ]
        case .print: [
            Work(45434,"as/web-large/DP130155","Under the Wave off Kanagawa","Katsushika Hokusai"),
            Work(56951,"as/web-large/DP121481","Pheasant Among Snow–laden Bamboo on Hillside","Utagawa Hiroshige"),
            Work(55716,"as/web-large/DP124488","Portrait of Oboshi Yuranosuke Yoshio","Utagawa Kuniyoshi")
        ]
        }
    }
    static func fetch(_ work: Work) async throws -> Data {
        let response = try await URLSessionHTTPClient().streamPart(work.image, headers: [:], maximum: 8_000_000)
        guard response.statusCode == 200, response.finalURL.host == work.image.host,
              response.finalURL.scheme == "https", response.mimeType == "image/jpeg",
              let source = CGImageSourceCreateWithData(response.data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceThumbnailMaxPixelSize: 100,
                  kCGImageSourceCreateThumbnailFromImageAlways: true] as CFDictionary) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return response.data
    }
}

struct SampleMenu: View {
    @ObservedObject var store: ClipStore
    @State private var outcome: String?
    var body: some View {
        Menu {
            ForEach(SampleGallery.allCases, id: \.self) { gallery in
                Button(LocalizedStringKey(gallery.rawValue)) {
                    outcome = nil
                    Task {
                        do {
                            let count = try await store.addSamples(gallery)
                            outcome = count == 0 ? "Already in Library" : "Added to Library"
                        } catch { outcome = "Could not add samples" }
                    }
                }
            }
        } label: { Label("Sample Collections", systemImage: "photo.stack") }
        .disabled(store.isBusy)
        Text(LocalizedStringKey(outcome ?? "Download three works from The Met.")).font(.caption).foregroundStyle(.secondary)
    }
}
