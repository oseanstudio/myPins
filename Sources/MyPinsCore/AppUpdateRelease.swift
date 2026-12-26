// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    private let components: [Int]

    public init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3,
              zip(parts, numbers).allSatisfy({ $0.1 >= 0 && String($0.1) == $0.0 }) else { return nil }
        components = numbers
    }

    public var description: String { components.map(String.init).joined(separator: ".") }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

public enum AppUpdateError: LocalizedError {
    case http(Int)
    case invalidRelease
    case invalidDownload

    public var errorDescription: String? {
        switch self {
        case .http(let status): "GitHub returned HTTP \(status)."
        case .invalidRelease: "GitHub did not provide a verified myPins installer."
        case .invalidDownload: "The downloaded installer did not match the published file."
        }
    }
}

public struct AppUpdateRelease: Sendable {
    private static let repository = "oseanstudio/myPins"
    public static let assetName = "myPins-macOS-Universal.dmg"
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    private static let releasesAPI = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=100")!
    // Older versions cannot preserve the shared source identifiers on canvas copies.
    public static let minimumRollbackVersion = AppVersion("0.6.41")!
    private static let maximumSize = 50 * 1024 * 1024

    public let version: AppVersion
    private let size: Int
    public let digest: String
    private let mobile: Bool
    public static let mobileAsset = "myPins-iOS-LiveContainer.ipa"

    public var downloadURL: URL {
        if mobile {
            return URL(string: "https://github.com/\(Self.repository)/releases/download/ios-v\(version)/\(Self.mobileAsset)")!
        }
        return URL(string: "https://github.com/\(Self.repository)/releases/download/v\(version)/\(Self.assetName)")!
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int
        let digest: String?
    }

    public static func parse(_ data: Data, newerThan current: AppVersion) throws -> Self? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { return nil }
        guard release.tag_name.hasPrefix("v"),
              let version = AppVersion(String(release.tag_name.dropFirst())) else {
            throw AppUpdateError.invalidRelease
        }
        guard version > current else { return nil }
        return try validated(release, version: version, mobile: false)
    }

    public static func parseMobile(_ data: Data) throws -> Self {
        let releases = try JSONDecoder().decode([Release].self, from: data)
        let candidates = releases.compactMap { release -> (AppVersion, Release)? in
            guard !release.draft, release.tag_name.hasPrefix("ios-v"),
                  let version = AppVersion(String(release.tag_name.dropFirst(5))) else { return nil }
            return (version, release)
        }
        guard let (version, release) = candidates.max(by: { $0.0 < $1.0 }) else {
            throw AppUpdateError.invalidRelease
        }
        return try validated(release, version: version, mobile: true)
    }

    public static func latestMobile() async throws -> Self {
        try parseMobile(await releaseFeed())
    }

    static func parsePrevious(_ data: Data, before current: AppVersion) throws -> Self? {
        let releases = try JSONDecoder().decode([Release].self, from: data)
        let candidates = releases.compactMap { release -> (AppVersion, Release)? in
            guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
                  let version = AppVersion(String(release.tag_name.dropFirst())),
                  version < current, version >= minimumRollbackVersion else { return nil }
            return (version, release)
        }
        guard let (version, release) = candidates.max(by: { $0.0 < $1.0 }) else { return nil }
        return try validated(release, version: version, mobile: false)
    }

    public static func previous(before current: AppVersion) async throws -> Self? {
        try parsePrevious(await releaseFeed(), before: current)
    }

    private static func releaseFeed() async throws -> Data {
        var request = URLRequest(url: releasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("myPins", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppUpdateError.http(status) }
        return data
    }

    private static func validated(_ release: Release, version: AppVersion, mobile: Bool) throws -> Self {
        let assets = release.assets.filter { $0.name == (mobile ? mobileAsset : assetName) && $0.state == "uploaded" }
        guard assets.count == 1, let asset = assets.first,
              (1...maximumSize).contains(asset.size),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw AppUpdateError.invalidRelease
        }
        let checksum = digest.dropFirst("sha256:".count)
        guard checksum.count == 64, checksum.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw AppUpdateError.invalidRelease
        }
        return Self(version: version, size: asset.size, digest: String(checksum), mobile: mobile)
    }

    public static func latest(newerThan current: AppVersion) async throws -> Self? {
        var request = URLRequest(url: latestAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("myPins/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw AppUpdateError.http(status) }
        return try parse(data, newerThan: current)
    }

    public func download(to destination: URL, replacingExisting: Bool = false) async throws {
        let (file, response) = try await Self.session.download(from: downloadURL)
        defer { try? FileManager.default.removeItem(at: file) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppUpdateError.http(status) }
        try saveDownload(at: file, to: destination, replacingExisting: replacingExisting)
    }

    public func verifyDownload(at file: URL) throws {
        _ = try verifiedContents(at: file)
    }

    func saveDownload(at file: URL, to destination: URL, replacingExisting: Bool) throws {
        let data = try verifiedContents(at: file)
        if replacingExisting {
            try data.write(to: destination, options: .atomic)
        } else {
            try FileManager.default.moveItem(at: file, to: destination)
        }
    }

    private func verifiedContents(at file: URL) throws -> Data {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count == size, VaultCrypto.sha256Hex(data) == digest else {
            throw AppUpdateError.invalidDownload
        }
        return data
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 180
        return URLSession(configuration: configuration)
    }()
}
