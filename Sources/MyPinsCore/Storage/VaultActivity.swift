// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Darwin

/// A hint for foreground polling. A missed File Provider event can delay a
/// refresh but never suppress the periodic reconciliation or an explicit one.
public final class VaultActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    private var invalid = false
    private var sources: [DispatchSourceFileSystemObject] = []
    private let deadline: ContinuousClock.Instant

    public init(root: URL, now: ContinuousClock.Instant = .now) {
        deadline = now.advanced(by: .seconds(30))
        for name in ["", "clips", "ink", "media"] {
            let url = name.isEmpty ? root : root.appendingPathComponent(name)
            let fd = open(url.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            if fd < 0 {
                // The optional ink directory is created on the first stroke.
                if name != "ink" || errno != ENOENT { lock.withLock { invalid = true } }
                continue
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .revoke, .attrib, .extend], queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in self?.markChanged() }
            source.setCancelHandler { close(fd) }
            sources.append(source)
            source.resume()
        }
    }

    private func markChanged() { lock.withLock { changed = true } }
    public func needsRefresh(now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock { invalid || changed || now >= deadline }
    }
    deinit { sources.forEach { $0.cancel() } }
}
