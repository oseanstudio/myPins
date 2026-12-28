// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import SQLite3
import NaturalLanguage

// MARK: - Sort Mode

/// Controls browse ordering. A search query uses BM25 relevance first.
public enum SortMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Media-richness + recency + favorites heuristic (default). Best for browsing.
    case smart = "Smart"
    /// Most-recently saved first (pure chronological).
    case newest = "Newest"
    /// Clips with most media items first, then newest.
    case nameAscending = "Name A–Z"
    case nameDescending = "Name Z–A"
    case oldest = "Oldest"
    case created = "Date Created"
    case duration = "Longest First"
    case largest = "Largest"
    case random = "Shuffle"
    case custom = "Custom Order"
    case mostMedia = "Most Media"
    /// Weighted lexical relevance when a search is active.
    case relevance = "Relevance"

    public static let browseModes: [Self] = [.smart, .newest, .oldest, .nameAscending, .nameDescending, .mostMedia, .largest, .created, .duration, .random, .custom]
    public var id: String { rawValue }
    public var title: String { AppLanguage.text(self == .smart ? "Recommended" : rawValue) }

    public var explanation: String {
        switch self {
        case .oldest, .nameDescending, .nameAscending, .largest, .created, .duration, .random, .custom: title
        case .smart: AppLanguage.text("Boosts favorites, recently saved pins, and pins with media.")
        case .newest: AppLanguage.text("Shows recently saved pins first.")
        case .mostMedia: AppLanguage.text("Shows pins with the most attachments first.")
        case .relevance: AppLanguage.text("Shows the closest matches to your search first.")
        }
    }

    public var systemImage: String {
        switch self {
        case .random: return "shuffle"
        case .custom: return "arrow.up.arrow.down"
        case .oldest: return "clock.arrow.circlepath"
        case .created: return "calendar"
        case .duration: return "timer"
        case .largest: return "externaldrive"
        case .nameAscending, .nameDescending: return "textformat.abc"
        case .smart:    return "sparkles"
        case .newest:   return "clock"
        case .mostMedia: return "photo.stack"
        case .relevance: return "magnifyingglass"
        }
    }
}

public enum SearchIndexError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "Failed to open search index: \(msg)"
        case .prepareFailed(let msg): return "Failed to prepare SQL statement: \(msg)"
        case .stepFailed(let msg): return "Failed to execute SQL statement: \(msg)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private final class SQLiteHandle: @unchecked Sendable {
    let pointer: OpaquePointer?

    init(_ pointer: OpaquePointer?) {
        self.pointer = pointer
    }

    deinit {
        if let pointer {
            sqlite3_close(pointer)
        }
    }
}

/// Nogon-inspired local SQLite + FTS5 full-text search index.
/// A local or in-memory index of `@usernames`, post captions, dead URLs, and full archived text.
public actor SearchIndex {
    private let handle: SQLiteHandle
    private var db: OpaquePointer? { handle.pointer }
    public let databaseURL: URL

    private static let smartScoreSQL = """
    ((c.smart_base_score
      + mypins_recency(strftime('%s', 'now') - c.saved_at)
      + CASE WHEN c.uploader_handle != '' AND NOT EXISTS (
          SELECT 1 FROM clips AS other
          WHERE other.platform = c.platform
            AND other.uploader_handle = c.uploader_handle COLLATE NOCASE
            AND other.id != c.id
        ) THEN 5 ELSE 0 END
     ) * (1 + c.is_favorite)) DESC
    """

    public init(databaseURL: URL, inMemory: Bool = false) throws {
        self.databaseURL = databaseURL
        if !inMemory {
            try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        var rawHandle: OpaquePointer?
        if sqlite3_open_v2(
            inMemory ? ":memory:" : databaseURL.path,
            &rawHandle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) != SQLITE_OK {
            let message = rawHandle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let rawHandle { sqlite3_close(rawHandle) }
            throw SearchIndexError.openFailed(message)
        }
        guard let rawHandle else { throw SearchIndexError.openFailed("SQLite returned no connection") }
        self.handle = SQLiteHandle(rawHandle)
        sqlite3_busy_timeout(rawHandle, 5_000)
        if inMemory { try Self.executeSQL("PRAGMA temp_store = MEMORY;", db: rawHandle) }
        try Self.registerRecencyScore(db: rawHandle)
        try Self.bootstrapSchema(db: rawHandle)
    }

    private static func registerRecencyScore(db: OpaquePointer) throws {
        let result = sqlite3_create_function_v2(
            db, "mypins_recency", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil,
            { context, _, arguments in
                guard let arguments else { return }
                let hours = max(0, sqlite3_value_double(arguments[0])) / 3_600
                let score = 20 / (1 + log1p(hours) / log1p(24))
                sqlite3_result_double(context, score)
            }, nil, nil, nil
        )
        guard result == SQLITE_OK else {
            throw SearchIndexError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func bootstrapSchema(db: OpaquePointer) throws {
        try executeSQL("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;", db: db)
        let schema = """
        CREATE TABLE IF NOT EXISTS clips (
            id TEXT PRIMARY KEY,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            post_text TEXT NOT NULL,
            raw_extracted_text TEXT NOT NULL,
            uploader_handle TEXT NOT NULL,
            uploader_display_name TEXT NOT NULL,
            platform TEXT NOT NULL,
            tags TEXT NOT NULL,
            folder TEXT NOT NULL DEFAULT '',
            notes TEXT NOT NULL,
            media_count INTEGER NOT NULL DEFAULT 0,
            smart_base_score INTEGER NOT NULL DEFAULT 0,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            is_archived INTEGER NOT NULL DEFAULT 0,
            saved_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            json_blob BLOB NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_clips_saved_at ON clips(saved_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_handle ON clips(uploader_handle);
        CREATE INDEX IF NOT EXISTS idx_clips_platform_handle ON clips(platform, uploader_handle COLLATE NOCASE);

        CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(
            id UNINDEXED,
            url,
            title,
            post_text,
            raw_extracted_text,
            uploader_handle,
            uploader_display_name,
            platform,
            tags,
            notes,
            tokenize='unicode61 tokenchars ''@_.-'''
        );
        """
        try transaction(db: db) { db in
            try executeSQL(schema, db: db)
            if try !hasClipColumn("folder", db: db) {
                try executeSQL("ALTER TABLE clips ADD COLUMN folder TEXT NOT NULL DEFAULT '';", db: db)
            }
            try backfillSmartScoresIfNeeded(db: db)
            // Older indexes generated FTS rowids independently. Re-key them in one
            // transaction, including after VACUUM renumbers ordinary table rowids.
            let mismatch = try prepare("""
                SELECT 1 FROM clips_fts f LEFT JOIN clips c ON c.rowid = f.rowid
                WHERE f.id IS NOT c.id LIMIT 1
                """, db: db)
            let result = sqlite3_step(mismatch)
            sqlite3_finalize(mismatch)
            if result == SQLITE_ROW {
                try executeSQL("""
                    CREATE TEMP TABLE old_search AS SELECT * FROM clips_fts;
                    DELETE FROM clips_fts;
                    INSERT INTO clips_fts(rowid,id,url,title,post_text,raw_extracted_text,uploader_handle,uploader_display_name,platform,tags,notes)
                    SELECT c.rowid,f.* FROM old_search f JOIN clips c ON f.id = c.id;
                    DROP TABLE old_search;
                    """, db: db)
            } else if result != SQLITE_DONE {
                throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private static func hasClipColumn(_ name: String, db: OpaquePointer) throws -> Bool {
        let column = try prepare("SELECT 1 FROM pragma_table_info('clips') WHERE name = ?1;", db: db)
        defer { sqlite3_finalize(column) }
        bindText(column, index: 1, value: name)
        let status = sqlite3_step(column)
        if status == SQLITE_ROW { return true }
        guard status == SQLITE_DONE else {
            throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return false
    }

    private static func backfillSmartScoresIfNeeded(db: OpaquePointer) throws {
        guard try !hasClipColumn("smart_base_score", db: db) else { return }
        try executeSQL("ALTER TABLE clips ADD COLUMN smart_base_score INTEGER NOT NULL DEFAULT 0;", db: db)

        let select = try prepare("SELECT rowid, json_blob FROM clips;", db: db)
        defer { sqlite3_finalize(select) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var scores: [(rowID: Int64, score: Int)] = []
        var result = sqlite3_step(select)
        while result == SQLITE_ROW {
            if let clip = decodeClip(select, column: 1, decoder: decoder) {
                scores.append((sqlite3_column_int64(select, 0), smartBaseScore(for: clip)))
            }
            result = sqlite3_step(select)
        }
        guard result == SQLITE_DONE else {
            throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }

        let update = try prepare("UPDATE clips SET smart_base_score = ?1 WHERE rowid = ?2;", db: db)
        defer { sqlite3_finalize(update) }
        for (rowID, score) in scores {
            sqlite3_bind_int64(update, 1, Int64(score))
            sqlite3_bind_int64(update, 2, rowID)
            guard sqlite3_step(update) == SQLITE_DONE else {
                throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
            sqlite3_reset(update)
        }
    }

    private static func smartBaseScore(for clip: Clip) -> Int {
        clip.mediaRichness + (clip.usedStructuredExtraction == true ? 10 : 0) + (clip.postText.count > 200 ? 5 : 0)
    }

    private static func prepare(_ sql: String, db: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SearchIndexError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        return statement
    }

    private static func executeSQL(_ sql: String, db: OpaquePointer) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw SearchIndexError.stepFailed(message)
        }
    }

    // Pass the connection into the synchronous body instead of capturing the
    // actor's pointer at the call site.
    private static func transaction(db: OpaquePointer, _ body: (OpaquePointer) throws -> Void) throws {
        try executeSQL("BEGIN IMMEDIATE;", db: db)
        do {
            try body(db)
            try executeSQL("COMMIT;", db: db)
        } catch {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw error
        }
    }

    // Never persist Swift hash values. This cache is valid only for the
    // current SQLite connection after its first complete vault scan.
    private var indexed: [UUID: Clip]?
    private lazy var embedding = NLEmbedding.sentenceEmbedding(for: .english)
    private var vectors: [UUID: [Double]] = [:]

    private func related(_ clips: [Clip], to phrase: String) throws -> [Clip] {
        var exact = [Clip]()
        let target = embedding?.vector(for: phrase)
        var scored = [(Clip, Double)]()
        for pin in clips {
            try Task.checkCancellation()
            let terms = [pin.displayTitle, pin.context ?? "", pin.tags.joined(separator: " "),
                         (pin.visual?.labels ?? []).joined(separator: " "), pin.notes, pin.postText, pin.visual?.text ?? ""]
            if pin.reference.localizedCaseInsensitiveContains(phrase) || terms.contains(where: { $0.localizedCaseInsensitiveContains(phrase) }) {
                exact.append(pin)
                continue
            }
            guard let embedding, let target else { continue }
            let text = String(terms.joined(separator: " ").prefix(768))
            guard let vector = vectors[pin.id] ?? embedding.vector(for: text) else { continue }
            vectors[pin.id] = vector
            var dot = 0.0, left = 0.0, right = 0.0
            for (a,b) in zip(target, vector) {
                dot += a*b; left += a*a; right += b*b
            }
            let score = dot / max(sqrt(left*right), 0.000001)
            scored.append((pin, score))
        }
        return exact + scored.sorted { $0.1 > $1.1 }.prefix(MeaningLimit.current).map(\.0)
    }

    public func upsert(_ clip: Clip) throws {
        guard let db else { return }
        try Self.transaction(db: db) { db in
            try Self.writeClips([clip], db: db)
        }
        vectors[clip.id] = nil
        cachedSidebar = nil
        indexed?[clip.id] = clip
    }

    // Compile each statement once per transaction, not once per pin.
    private static func writeClips<C: Sequence>(_ clips: C, db: OpaquePointer) throws where C.Element == Clip {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let upsertSQL = """
        INSERT INTO clips (
            id, url, title, post_text, raw_extracted_text,
            uploader_handle, uploader_display_name, platform,
            tags, notes, media_count, smart_base_score,
            is_favorite, is_archived,
            saved_at, updated_at, json_blob, folder
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18)
        ON CONFLICT(id) DO UPDATE SET
            url = excluded.url,
            title = excluded.title,
            post_text = excluded.post_text,
            raw_extracted_text = excluded.raw_extracted_text,
            uploader_handle = excluded.uploader_handle,
            uploader_display_name = excluded.uploader_display_name,
            platform = excluded.platform,
            tags = excluded.tags,
            notes = excluded.notes,
            media_count = excluded.media_count,
            smart_base_score = excluded.smart_base_score,
            is_favorite = excluded.is_favorite,
            is_archived = excluded.is_archived,
            saved_at = excluded.saved_at,
            updated_at = excluded.updated_at,
            json_blob = excluded.json_blob,
            folder = excluded.folder;
        """

        let ftsSQL = """
        INSERT OR REPLACE INTO clips_fts (rowid,
            id, url, title, post_text, raw_extracted_text,
            uploader_handle, uploader_display_name, platform, tags, notes
        ) VALUES ((SELECT rowid FROM clips WHERE id = ?1), ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
        """
        let stmt = try Self.prepare(upsertSQL, db: db)
        defer { sqlite3_finalize(stmt) }

        let ftsStmt = try Self.prepare(ftsSQL, db: db)
        defer { sqlite3_finalize(ftsStmt) }

        for clip in clips {
            let jsonData = try encoder.encode(clip)
            sqlite3_reset(stmt)
            sqlite3_reset(ftsStmt)
            let idStr = clip.id.uuidString
            let handle = clip.uploaderHandle ?? ""
            let displayName = clip.uploaderDisplayName ?? ""
            let tagsJoined = clip.tags.joined(separator: " ")

            bindText(stmt, index: 1, value: idStr)
            bindText(stmt, index: 2, value: clip.url)
            bindText(stmt, index: 3, value: clip.title)
            bindText(stmt, index: 4, value: clip.postText)
            bindText(stmt, index: 5, value: clip.rawExtractedText)
            bindText(stmt, index: 6, value: handle)
            bindText(stmt, index: 7, value: displayName)
            bindText(stmt, index: 8, value: clip.platform)
            bindText(stmt, index: 9, value: tagsJoined)
            bindText(stmt, index: 10, value: clip.notes)
            sqlite3_bind_int64(stmt, 11, Int64(clip.media.count))
            sqlite3_bind_int64(stmt, 12, Int64(Self.smartBaseScore(for: clip)))
            sqlite3_bind_int(stmt, 13, clip.isFavorite ? 1 : 0)
            sqlite3_bind_int(stmt, 14, clip.isArchived ? 1 : 0)
            sqlite3_bind_double(stmt, 15, clip.savedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 16, clip.updatedAt.timeIntervalSince1970)
            jsonData.withUnsafeBytes { bytes in
                _ = sqlite3_bind_blob(stmt, 17, bytes.baseAddress, Int32(jsonData.count), sqliteTransient)
            }
            bindText(stmt, index: 18, value: clip.folder ?? "")

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }

            bindText(ftsStmt, index: 1, value: idStr)
            bindText(ftsStmt, index: 2, value: clip.url)
            bindText(ftsStmt, index: 3, value: clip.title)
            bindText(ftsStmt, index: 4, value: clip.postText)
            bindText(ftsStmt, index: 5, value: clip.rawExtractedText)
            bindText(ftsStmt, index: 6, value: handle)
            bindText(ftsStmt, index: 7, value: displayName)
            bindText(ftsStmt, index: 8, value: clip.platform)
            bindText(ftsStmt, index: 9, value: tagsJoined)
            let extra = [clip.notes, clip.context ?? "", clip.visual?.text ?? "", (clip.visual?.labels ?? []).joined(separator: " "), (clip.sourceLinks ?? []).joined(separator: " ")]
            bindText(ftsStmt, index: 10, value: extra.joined(separator: " "))

            guard sqlite3_step(ftsStmt) == SQLITE_DONE else {
                throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    public func delete(id: UUID) throws {
        guard let db else { return }
        try Self.transaction(db: db) { db in
            try Self.remove(id, from: db)
        }
        vectors[id] = nil
        cachedSidebar = nil
        indexed?[id] = nil
    }

    private static func remove(_ id: UUID, from db: OpaquePointer) throws {
            let idStr = id.uuidString
            try Self.deleteFTSRow(id: idStr, db: db)
            let stmt = try Self.prepare("DELETE FROM clips WHERE id = ?1;", db: db)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, index: 1, value: idStr)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
    }

    public func replaceAll(with clips: [Clip], rebuild: Bool = false) throws {
        guard let db else { return }
        let next = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let previous = rebuild ? nil : indexed
        if let previous, previous == next { return }
        try Self.transaction(db: db) { db in
            if let previous {
                for id in previous.keys where next[id] == nil { try Self.remove(id, from: db) }
            } else {
                try Self.executeSQL("DELETE FROM clips; DELETE FROM clips_fts;", db: db)
            }
            try Self.writeClips(next.values.lazy.filter { previous?[$0.id] != $0 }, db: db)
        }
        vectors = vectors.filter { next[$0.key] != nil && previous?[$0.key] == next[$0.key] }
        cachedSidebar = nil
        indexed = next
    }

    private var cachedSidebar: SidebarCounts?

    func sidebarCounts() -> SidebarCounts {
        if let cachedSidebar { return cachedSidebar }
        guard let indexed else { return SidebarCounts() }
        let counts = SidebarCounts(indexed.values)
        cachedSidebar = counts
        return counts
    }

    struct QuickMatch: Sendable, Identifiable {
        let id: UUID
        let title: String
        let detail: String

        init(_ pin: Clip) {
            id = pin.id
            let parts = [pin.title, pin.postText, pin.url]
            title = parts.lazy.map { String($0.prefix(110)).trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "…"
            detail = [pin.uploaderDisplayName ?? pin.uploaderHandle, pin.folder, pin.siteName]
                .compactMap { $0 }.filter { !$0.isEmpty }.map { String($0.prefix(44)) }.joined(separator: " · ")
        }
    }

    // Rank indexed text without decoding full notes or media on each keystroke.
    func quickMatches(_ text: String, limit: Int = 12) throws -> [QuickMatch] {
        guard let db, let indexed, limit > 0,
              let pattern = Self.buildFTSQuery(from: String(text.prefix(240))) else { return [] }
        let stmt = try Self.prepare("""
            SELECT id FROM clips_fts WHERE clips_fts MATCH ?1
            ORDER BY bm25(clips_fts, 0, 1, 3, 2, 1, 4, 3, 1.5, 2.5, 2), id;
            """, db: db)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, index: 1, value: pattern)
        var matches = [QuickMatch]()
        while matches.count < limit {
            try Task.checkCancellation()
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db))) }
            guard let value = sqlite3_column_text(stmt, 0), let id = UUID(uuidString: String(cString: value)),
                  let pin = indexed[id], !pin.isArchived, pin.trashedAt == nil else { continue }
            matches.append(QuickMatch(pin))
        }
        return matches
    }

    func missingSnapshots(style: LinkAppearance) -> [SnapshotQueue.Job] {
        guard let indexed else { return [] }
        return indexed.values.filter { WebSnapshot.eligible($0, style: style) }
            .sorted { $0.savedAt > $1.savedAt }.map(SnapshotQueue.Job.init)
    }

    func activePins(_ ids: [UUID]) -> [Clip] {
        ids.compactMap { indexed?[$0] }.filter { !$0.isArchived && $0.trashedAt == nil }
    }

    func savedLink(_ url: String, linkOnly: Bool) -> Clip? {
        indexed?.values.filter {
            $0.trashedAt == nil && !$0.isArchived && $0.url == url &&
                (linkOnly ? $0.media.isEmpty && $0.archiveStatus != .partial : $0.linkAppearance != .title || !$0.media.isEmpty)
        }.min { $0.savedAt < $1.savedAt }
    }

    func matchingImportedFile(hash: String, filename: String, collections: Set<String>) -> Clip? {
        guard let indexed else { return nil }
        var match: Clip?
        for pin in indexed.values where pin.matchesImportedFile(hash: hash, filename: filename, collections: collections) {
            if match != nil { return nil }
            match = pin
        }
        return match
    }

    func matchingFile(_ hash: String) -> UUID? {
        indexed?.values.filter { !$0.isArchived && LibraryInventory.identity($0) == "file:" + hash }
            .min { $0.savedAt < $1.savedAt }?.id
    }

    func clipCount() throws -> Int {
        guard let db else { return 0 }
        let statement = try Self.prepare("SELECT COUNT(*) FROM clips;", db: db)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func folderNames() throws -> [String] {
        guard let db else { return [] }
        let statement = try Self.prepare("SELECT folder FROM clips WHERE folder <> '' UNION SELECT value FROM clips, json_each(CAST(json_blob AS TEXT), '$.additionalFolders') ORDER BY folder COLLATE NOCASE, folder;", db: db)
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 0) {
                names.append(String(cString: name))
            }
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else {
            throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return names
    }

    public func search(
        query: String, filter: ClipFilter = .all, limit: Int = 200, sort: SortMode = .smart, folder: String? = nil, folders: Set<String> = [], tagGroups: [String:Set<String>] = [:]
    ) throws -> [Clip] {
        guard let db else { return [] }
        let similar = query.lowercased().hasPrefix("similar:") ? String(query.dropFirst(8)).trimmingCharacters(in: .whitespaces) : ""
        var request = LibraryQuery(similar.isEmpty ? query : "")
        for (name, tags) in tagGroups { request.groups[name.lowercased()] = tags }
        let ftsQuery = Self.buildFTSQuery(from: request.text)

        var conditions: [String] = []
        switch filter {
        case .all:
            conditions.append("c.is_archived = 0")
        case .inbox:
            conditions.append("c.is_archived = 0 AND c.folder = ''")
        case .links:
            conditions.append("c.is_archived = 0 AND (c.url LIKE 'https://%' OR c.url LIKE 'http://%') AND c.url NOT LIKE 'https://clipboard.local/%'")
        case .notes:
            conditions.append("c.is_archived = 0 AND c.url = '\(Clip.clipboardTextURL)'")
        case .colors:
            conditions.append("""
            c.is_archived = 0 AND c.url = '\(Clip.clipboardFileURL)'
            AND json_extract(CAST(c.json_blob AS TEXT), '$.visual.labels') = '["color"]'
            """)
        case .withMedia:
            conditions.append("c.is_archived = 0 AND c.media_count > 0")
        case .favorites:
            conditions.append("c.is_favorite = 1 AND c.is_archived = 0")
        case .trash:
            conditions.append("1=1")
        case .archived:
            conditions.append("c.is_archived = 1")
        }


        let json = "CAST(c.json_blob AS TEXT)"
        // After a complete scan the actor owns the current records. Let SQLite
        // order IDs and handle FTS, without parsing every attachment and note.
        let cache = indexed
        let projection = cache == nil ? "c.json_blob" : "c.id"
        if cache == nil {
            conditions.append("json_extract(\(json), '$.trashedAt') IS " + (filter == .trash ? "NOT NULL" : "NULL"))
        }
        if folder != nil {
            conditions.append("""
            (c.folder = ?3 OR instr(c.folder, ?3 || '/') = 1 OR EXISTS (
                SELECT 1 FROM json_each(\(json), '$.additionalFolders') a
                WHERE a.value = ?3 OR instr(a.value, ?3 || '/') = 1))
            """)
        }
        let newestOrder = "c.saved_at DESC, c.id ASC"
        let smartOrder = "\(Self.smartScoreSQL), \(newestOrder)"
        let orderBy: String
        if ftsQuery != nil {
            // Weights start with the unindexed ID column, followed by URL, title, text,
            // raw text, handle, display name, platform, tags and notes.
            orderBy = "bm25(clips_fts, 0, 1, 3, 2, 1, 4, 3, 1.5, 2.5, 2), \(smartOrder)"
        } else {
            switch sort {
            case .smart, .relevance:
                orderBy = smartOrder
            case .oldest: orderBy = "c.saved_at ASC, c.id ASC"
            case .largest, .created, .duration, .nameAscending, .nameDescending, .random, .custom: orderBy = newestOrder
            case .newest:
                orderBy = newestOrder
            case .mostMedia:
                orderBy = "c.media_count DESC, \(newestOrder)"
            }
        }

        let sql: String
        if ftsQuery != nil {
            conditions.append("clips_fts MATCH ?1")
            let whereClause = conditions.joined(separator: " AND ")
            sql = """
            SELECT \(projection)
            FROM clips c
            JOIN clips_fts ON c.id = clips_fts.id
            WHERE \(whereClause)
            ORDER BY \(orderBy)
            LIMIT ?2;
            """
        } else {
            let whereClause = conditions.isEmpty ? "1=1" : conditions.joined(separator: " AND ")
            sql = """
            SELECT \(projection)
            FROM clips c
            WHERE \(whereClause)
            ORDER BY \(orderBy)
            LIMIT ?2;
            """
        }

        let stmt = try Self.prepare(sql, db: db)
        defer { sqlite3_finalize(stmt) }

        if let ftsQuery {
            Self.bindText(stmt, index: 1, value: ftsQuery)
        }
        let fullScan = !folders.isEmpty || !similar.isEmpty || !request.terms.isEmpty || [.nameAscending, .nameDescending, .largest, .created, .duration, .random].contains(sort)
        sqlite3_bind_int64(stmt, 2, fullScan || cache != nil ? -1 : Int64(limit))
        if let folder { Self.bindText(stmt, index: 3, value: folder) }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var results: [Clip] = []
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            try Task.checkCancellation()
            let record: Clip?
            if let cache {
                guard let raw = sqlite3_column_text(stmt, 0), let id = UUID(uuidString: String(cString: raw)) else {
                    throw SearchIndexError.stepFailed("Invalid pin identifier")
                }
                record = cache[id]
            } else {
                record = Self.decodeClip(stmt, column: 0, decoder: decoder)
            }
            if let clip = record, (clip.trashedAt != nil) == (filter == .trash),
               folders.isEmpty || clip.paths.contains(where: { path in folders.contains { path == $0 || path.hasPrefix($0 + "/") } }) {
                results.append(clip)
                if !fullScan, limit > 0, results.count == limit {
                    return request.apply(results, folder: folder, filter: filter, sort: ftsQuery == nil ? sort : .relevance, limit: limit)
                }
            }
            result = sqlite3_step(stmt)
        }
        guard result == SQLITE_DONE else {
            throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        if !similar.isEmpty {
            let ranked = try related(results, to: similar)
            return limit < 0 ? ranked : Array(ranked.prefix(limit))
        }
        return request.apply(results, folder: folder, filter: filter, sort: ftsQuery == nil ? sort : .relevance, limit: limit)
    }

    private static func decodeClip(_ statement: OpaquePointer, column: Int32, decoder: JSONDecoder) -> Clip? {
        guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        return try? decoder.decode(Clip.self, from: data)
    }

    /// Converts arbitrary user queries (including `@user`, URLs, punctuation) into safe FTS5 prefix queries.
    public static func buildFTSQuery(from raw: String) -> String? {
        let tokens = raw
            .split(whereSeparator: { $0.isWhitespace })
            .map { token -> String in
                let escaped = String(token).replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
        guard !tokens.isEmpty else { return nil }
        return tokens.joined(separator: " AND ")
    }

    private static func deleteFTSRow(id: String, db: OpaquePointer) throws {
        let stmt = try Self.prepare("DELETE FROM clips_fts WHERE rowid = (SELECT rowid FROM clips WHERE id = ?1);", db: db)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SearchIndexError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }
}
