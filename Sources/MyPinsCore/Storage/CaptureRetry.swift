// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CryptoKit

// Per-library, local to the device that made the media request. No URLs or
// post contents are stored outside the vault. Other devices just sync the pin.
struct CaptureRetry: Codable, Equatable, Sendable {
    let id: UUID
    let address: Data
    var date: Date
    var attempts = 0

    init(_ clip: Clip, after: Date) {
        id = clip.id
        date = after
        address = Data(SHA256.hash(data: Data(clip.url.utf8)))
    }

    func matches(_ clip: Clip) -> Bool {
        clip.id == id && clip.trashedAt == nil && !clip.isArchived && clip.media.isEmpty &&
        address == Data(SHA256.hash(data: Data(clip.url.utf8)))
    }

    static func deadline(_ header: String?, now: Date) -> Date? {
        let text = header?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var delay: Double = 900
        if let seconds = Double(text), seconds >= 0 {
            delay = seconds
        } else if !text.isEmpty {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.timeZone = TimeZone(secondsFromGMT: 0)
            fmt.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
            if let date = fmt.date(from: text) { delay = date.timeIntervalSince(now) }
        }
        guard delay.isFinite, delay <= 7 * 86400 else { return nil }
        return now.addingTimeInterval(max(60, delay))
    }

    static let key = "instagramMediaRetries"
    static func load(_ defaults: UserDefaults) -> [Self] {
        guard let data = defaults.data(forKey: key),
              let jobs = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return jobs
    }
    static func save(_ jobs: [Self], to defaults: UserDefaults) {
        if jobs.isEmpty { defaults.removeObject(forKey: key) }
        else if let bytes = try? JSONEncoder().encode(jobs) { defaults.set(bytes, forKey: key) }
    }
}
