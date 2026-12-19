// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

public enum ImportArguments {
    public static func webBatch(_ values: [String], digest: String?, clipboard: String?) throws -> [URL] {
        let invalid = CocoaError(.fileReadCorruptFile)
        let inputs: [String]
        if let digest {
            guard values.count == 1, digest.count == 64, let text = clipboard, text.utf8.count <= 1_048_576,
                  VaultCrypto.sha256Hex(Data(text.utf8)) == digest else { throw invalid }
            inputs = try JSONDecoder().decode([String].self, from: Data(text.utf8))
            guard inputs.first == values.first else { throw invalid }
        } else { inputs = values }
        guard (1...180).contains(inputs.count) else { throw invalid }
        return try inputs.map { raw in
            guard raw.utf8.count < 16384, let url = URL(string: raw), url.host?.isEmpty == false,
                  ["http","https"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil
                else { throw invalid }
            return url
        }
    }

    public static func resolve(_ arguments: [String]) throws -> [URL] {
        let invalid = CocoaError(.fileReadInvalidFileName)
        if arguments.first == "--open", arguments.count == 2 {
            let value = arguments[1]
            let prefix = "mypins://item/"
            guard let id = UUID(uuidString: value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value),
                  let link = URL(string: prefix + id.uuidString) else { throw invalid }
            return [link]
        }
        guard arguments.first == "--add", arguments.count > 1 else { throw invalid }
        var files = [URL]()
        var links = [URLQueryItem]()
        for input in arguments.dropFirst() {
            guard !input.isEmpty else { throw invalid }
            if let url = URL(string: input), let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme) {
                guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
                      url.absoluteString.utf8.count < 16384 else { throw invalid }
                links.append(URLQueryItem(name: "url", value: url.absoluteString))
            } else {
                let paths = FileManager.default.fileExists(atPath: input) ? [input] : input.components(separatedBy: ",")
                for path in paths {
                    guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { throw invalid }
                    files.append(URL(fileURLWithPath: path).standardizedFileURL)
                }
            }
        }
        if links.isEmpty { return files }
        guard files.isEmpty, links.count <= 180 else { throw invalid }
        var capture = URLComponents()
        capture.scheme = "mypins"
        capture.host = "capture"
        capture.queryItems = links
        guard let url = capture.url, url.absoluteString.utf8.count < 32000 else { throw invalid }
        return [url]
    }
}
