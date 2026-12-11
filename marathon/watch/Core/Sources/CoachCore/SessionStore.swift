// Finished runs on the device, one JSON file each (the compact session, as it is pasted). The watch
// keeps its own until the iPhone has them; the iPhone keeps the history the athlete copies from.

import Foundation

public final class SessionStore: @unchecked Sendable {
    public let directory: URL
    public let keep: Int
    private let lock = NSLock()

    public init(directory: URL, keep: Int = 60) {
        self.directory = directory
        self.keep = keep
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The file name for a session: its start time, safe on every file system.
    public static func fileName(for startedAt: String) -> String {
        String(startedAt.map { $0.isLetter || $0.isNumber ? $0 : "-" }) + ".json"
    }

    @discardableResult
    public func save(_ session: CompactSession) throws -> URL {
        try saveRaw(Data(session.json().utf8), startedAt: session.startedAt)
    }

    /// A session file as received (from the watch), validated by decoding it first.
    @discardableResult
    public func saveRaw(_ data: Data, startedAt: String? = nil) throws -> URL {
        let s = try CompactSession.decode(data)
        let url = directory.appendingPathComponent(Self.fileName(for: startedAt ?? s.startedAt))
        lock.lock(); defer { lock.unlock() }
        try data.write(to: url, options: .atomic)
        prune()
        return url
    }

    /// Newest first. Files that do not decode are skipped, not fatal.
    public func all() -> [CompactSession] {
        files().compactMap { try? CompactSession.decode(Data(contentsOf: $0)) }
    }

    public func url(for session: CompactSession) -> URL {
        directory.appendingPathComponent(Self.fileName(for: session.startedAt))
    }

    public func delete(_ session: CompactSession) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url(for: session))
    }

    func files() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        // The names are start times, so the name order is the time order.
        return urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func prune() {
        for old in files().dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
    }
}
