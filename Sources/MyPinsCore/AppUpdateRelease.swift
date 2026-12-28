// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    private let components: [Int]
    private let betaNumber: Int?
    public var isBeta: Bool { betaNumber != nil }
    public var marketingVersion: String { components.map(String.init).joined(separator: ".") }

    public init?(_ string: String) {
        let pieces = string.components(separatedBy: "-beta.")
        guard pieces.count <= 2 else { return nil }
        let parts = pieces[0].split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3, numbers.count == 3,
              zip(parts, numbers).allSatisfy({ $0.1 >= 0 && String($0.1) == $0.0 }) else { return nil }
        components = numbers
        if pieces.count == 2 {
            guard let number = Int(pieces[1]), number > 0, String(number) == pieces[1] else { return nil }
            betaNumber = number
        } else {
            betaNumber = nil
        }
    }

    public var description: String {
        if let betaNumber { return marketingVersion + "-beta.\(betaNumber)" }
        return marketingVersion
    }

    public static func packaged(in info: [String: Any]) -> AppVersion? {
        guard let marketing = info["CFBundleShortVersionString"] as? String,
              let stable = AppVersion(marketing), !stable.isBeta else { return nil }
        guard let suffix = info["myPinsReleaseVersion"] else { return stable }
        guard let text = suffix as? String, let version = AppVersion(text),
              version.marketingVersion == marketing else { return nil }
        return version
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.components != rhs.components { return lhs.components.lexicographicallyPrecedes(rhs.components) }
        guard let left = lhs.betaNumber else { return false }
        return rhs.betaNumber.map { left < $0 } ?? true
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

public struct AppReleaseHistoryPage: Sendable {
    public struct Entry: Identifiable, Sendable {
        public var version: AppVersion { package.version }
        public let date: Date?
        public let notesURL: URL
        public let notes: String?
        public var id: String { version.description }
        fileprivate let package: AppUpdateRelease

        public func rollback(before current: AppVersion, minimum: AppVersion) -> AppUpdateRelease? {
            guard !package.mobile, !version.isBeta,
                  version >= max(minimum, AppUpdateRelease.minimumRollbackVersion), version < current else { return nil }
            return package
        }
    }

    public let entries: [Entry]
    public let hasMore: Bool
}

public struct AppUpdateRelease: Sendable {
    private static let repository = "oseanstudio/myPins"
    public static let assetName = "myPins-macOS-Universal.dmg"
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    private static let releasesAPI = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=100")!
    // Older versions cannot preserve the shared source identifiers on canvas copies.
    public static let minimumRollbackVersion = AppVersion("0.6.41")!
    public static let minimumGroupedCanvasRollbackVersion = AppVersion("0.6.49")!
    private static let maximumSize = 50 * 1024 * 1024

    public let version: AppVersion
    private let size: Int
    public let digest: String
    fileprivate let mobile: Bool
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
        let published_at: String?
        let body: String?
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
              let version = AppVersion(String(release.tag_name.dropFirst())), !version.isBeta else {
            throw AppUpdateError.invalidRelease
        }
        guard version > current else { return nil }
        return try validated(release, version: version, mobile: false)
    }

    public static func parseMobile(_ data: Data) throws -> Self {
        let releases = try JSONDecoder().decode([Release].self, from: data)
        let candidates = releases.compactMap { release -> (AppVersion, Release)? in
            guard !release.draft, release.tag_name.hasPrefix("ios-v"),
                  let version = AppVersion(String(release.tag_name.dropFirst(5))), !version.isBeta else { return nil }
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

    static func parsePrevious(_ data: Data, before current: AppVersion, minimum: AppVersion = minimumRollbackVersion) throws -> Self? {
        let releases = try JSONDecoder().decode([Release].self, from: data)
        let candidates = releases.compactMap { release -> (AppVersion, Release)? in
            guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
                  let version = AppVersion(String(release.tag_name.dropFirst())),
                  !version.isBeta, version < current, version >= minimum else { return nil }
            return (version, release)
        }
        guard let (version, release) = candidates.max(by: { $0.0 < $1.0 }) else { return nil }
        return try validated(release, version: version, mobile: false)
    }

    public static func previous(before current: AppVersion, minimum: AppVersion = minimumRollbackVersion) async throws -> Self? {
        try parsePrevious(await releaseFeed(), before: current, minimum: minimum)
    }

    public static func history(page: Int, mobile: Bool, includeBeta: Bool = false) async throws -> AppReleaseHistoryPage {
        var components = URLComponents(url: releasesAPI, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "per_page", value: "16"),
            URLQueryItem(name: "page", value: String(page)),
        ]
        let (data, response) = try await fetchFeed(from: components.url!)
        return try parseHistory(data, link: response.value(forHTTPHeaderField: "Link"), mobile: mobile, includeBeta: includeBeta)
    }

    static func parseHistory(_ data: Data, link: String?, mobile: Bool, includeBeta: Bool = false) throws -> AppReleaseHistoryPage {
        let releases = try JSONDecoder().decode([Release].self, from: data)
        let prefix = mobile ? "ios-v" : "v"
        let dates = ISO8601DateFormatter()
        let entries = releases.compactMap { release -> AppReleaseHistoryPage.Entry? in
            guard !release.draft, release.tag_name.hasPrefix(prefix),
                  let version = AppVersion(String(release.tag_name.dropFirst(prefix.count))),
                  mobile ? !version.isBeta : (release.prerelease == version.isBeta && (!version.isBeta || includeBeta)),
                  let package = try? validated(release, version: version, mobile: mobile) else { return nil }
            let notes = URL(string: "https://github.com/\(repository)/releases/tag/\(prefix)\(version)")!
            let summary = release.body?.trimmingCharacters(in: .whitespacesAndNewlines)
            return AppReleaseHistoryPage.Entry(
                date: release.published_at.flatMap { dates.date(from: $0) }, notesURL: notes,
                notes: summary.flatMap { $0.isEmpty ? nil : String($0.prefix(12_000)) }, package: package
            )
        }
        let hasMore = link?.contains("rel=\"next\"") == true
        return AppReleaseHistoryPage(entries: entries, hasMore: hasMore)
    }

    private static func releaseFeed() async throws -> Data {
        try await fetchFeed(from: releasesAPI).0
    }

    private static func fetchFeed(from url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("myPins", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw AppUpdateError.http(0) }
        guard response.statusCode == 200 else { throw AppUpdateError.http(response.statusCode) }
        return (data, response)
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

    static func parseBeta(_ data: Data, newerThan current: AppVersion) throws -> Self? {
        let releases = try JSONDecoder().decode([Release].self, from: data)
        return releases.compactMap { release -> Self? in
            guard !release.draft, release.prerelease, release.tag_name.hasPrefix("v"),
                  let version = AppVersion(String(release.tag_name.dropFirst())), version.isBeta,
                  version > current else { return nil }
            return try? validated(release, version: version, mobile: false)
        }.max { $0.version < $1.version }
    }

    public static func latest(newerThan current: AppVersion, includeBeta: Bool) async throws -> Self? {
        let stable = try await latest(newerThan: current)
        guard includeBeta else { return stable }
        do {
            let beta = try parseBeta(await releaseFeed(), newerThan: stable?.version ?? current)
            return beta ?? stable
        } catch {
            if let stable { return stable }
            throw error
        }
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
