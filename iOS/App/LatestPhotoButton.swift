// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Photos

struct LatestPhotoButton: View {
    @ObservedObject var library: MobileLibrary
    let folder: String?
    @State private var busy = false
    @State private var saved = false
    @State private var failure: String?
    @State private var choose = false

    var body: some View {
        Button {
            let destination = folder
            capture {
                var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                if status == .notDetermined {
                    status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                }
                guard status == .authorized || status == .limited else {
                    choose = true
                    return false
                }
                let file = try await LatestMedia.export()
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                try await library.importFile(file, folder: destination)
                return true
            }
        } label: {
            if busy { ProgressView() }
            else { Label("Pin Latest Photo or Video", systemImage: saved ? "checkmark.circle.fill" : "photo.badge.plus").frame(width: 44, height: 44).contentShape(Rectangle()) }
        }
        .disabled(busy || saved)
        .sensoryFeedback(.success, trigger: saved) { _, value in value }
        .sheet(isPresented: $choose) {
            PhotoCapture { item in
                choose = false
                if let item {
                    capture {
                        try await library.paste(item, folder: folder)
                        return true
                    }
                }
            }.ignoresSafeArea()
        }
        .alert("Pin Latest Photo or Video", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Photos") { choose = true }
            Button("Cancel", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func capture(_ operation: @escaping @MainActor () async throws -> Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false; saved = false }
            do {
                if try await operation() {
                    busy = false
                    saved = true
                    try? await Task.sleep(for: .seconds(1.2))
                }
            } catch { failure = error.localizedDescription }
        }
    }
}

private enum LatestMedia {
    // Only query Photos in response to a tap. Fetch the resource for one visible item.
    static func export() async throws -> URL {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let asset: PHAsset?
        if #available(iOS 26, *) {
            // PhotoKit only accepts a restricted set of sort keys. Compare the public
            // property directly within Recently Added, without loading any image data.
            let recent = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRecentlyAdded, options: nil)
            let subset = recent.firstObject.map { PHAsset.fetchAssets(in: $0, options: options) }
            let visible = subset.flatMap { $0.count > 0 ? $0 : nil } ?? PHAsset.fetchAssets(with: options)
            var newest: PHAsset?
            for index in 0..<visible.count {
                let candidate = visible.object(at: index)
                if (candidate.addedDate ?? .distantPast) >= (newest?.addedDate ?? .distantPast) {
                    newest = candidate
                }
            }
            asset = newest
        } else {
            // Earlier iOS releases expose library order without an addedDate sort key.
            let library = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil)
            asset = library.firstObject.map { PHAsset.fetchAssets(in: $0, options: options) }?.lastObject
        }
        guard let asset else {
            throw NSError(domain: "myPins", code: 1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("No accessible photos or videos.", comment: "")])
        }
        let choices: [PHAssetResourceType] = asset.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = choices.compactMap({ kind in resources.first { $0.type == kind } }).first else {
            throw IncomingPin.CaptureError.unsupported
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let name = URL(fileURLWithPath: resource.originalFilename).lastPathComponent
            guard !name.isEmpty, ![".", "..", "/"].contains(name) else { throw IncomingPin.CaptureError.unsupported }
            let file = directory.appendingPathComponent(name)
            let request = PHAssetResourceRequestOptions()
            request.isNetworkAccessAllowed = true
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: request)
            return file
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
