import Foundation
import SQLite3

/// The persistent, on-device index. A single SQLite file holding one row per screenshot,
/// an FTS5 full-text index over the OCR text, and the semantic embedding as a BLOB.
///
/// Writes happen one screenshot at a time and commit immediately, so an interrupted
/// indexing run resumes instead of restarting. That resume ledger is the difference
/// between crashing at 300 images and calmly finishing 8,436.
public final class IndexStore {

    private var db: OpaquePointer?
    private let dbPath: String

    /// A single SQLite connection is not safe for concurrent use. Indexing, search, and the
    /// stats/counts refreshes all run on different threads, so every database operation is
    /// serialized through this queue. Without it, two overlapping prepares crash inside SQLite.
    private let queue = DispatchQueue(label: "com.isaiahmcpeak.shotfinder.indexstore")

    // SQLite wants this sentinel to know it should copy the bound string.
    private static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Run a database operation on the serial queue. Public methods funnel through this so the
    /// connection is only ever touched by one thread at a time. Internal helpers assume they are
    /// already on the queue and must NOT call this (that would deadlock).
    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        try queue.sync(execute: body)
    }

    /// In-memory cache of every row's embedding, keyed by id. Semantic search scores against
    /// this instead of reloading all rows (and their OCR text) from disk on every keystroke.
    /// Loaded lazily on first use and kept in sync as rows are upserted.
    private var embeddingCache: [Int64: [Float]]?

    /// The folder path assigned to rows that predate source tracking, so the whole existing
    /// index is attributed to where it actually came from during migration.
    private let defaultSource: String

    /// - Parameter defaultSource: folder path for rows migrated from before source tracking.
    ///   Defaults to ~/Screenshots, which is where the entire pre-existing index came from.
    public init(path: String, defaultSource: String? = nil) throws {
        self.dbPath = path
        self.defaultSource = defaultSource ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Screenshots", isDirectory: true).path
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            throw IndexError.openFailed(message)
        }
        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
        try createSchema()
        try migrate()
    }

    deinit {
        if db != nil { sqlite3_close(db) }
    }

    // MARK: - Schema

    private func createSchema() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS screenshots (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            path TEXT NOT NULL UNIQUE,
            filename TEXT NOT NULL,
            captured_at REAL NOT NULL,
            indexed_at REAL NOT NULL,
            modified_at REAL NOT NULL,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            ocr_text TEXT NOT NULL,
            palette TEXT NOT NULL,
            signals TEXT NOT NULL,
            image_labels TEXT NOT NULL DEFAULT '',
            embedding BLOB
        );
        """)

        // Full-text index over OCR text AND recognized image labels, so a query keyword-matches
        // both the text on the screen and what the picture depicts. The two columns are indexed
        // separately (not concatenated) so a future feature could weight or query them apart,
        // while a bare `MATCH` still searches across both.
        try exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS ocr_fts USING fts5(
            ocr_text,
            image_labels,
            content='screenshots',
            content_rowid='id'
        );
        """)

        // Keep the FTS index in sync with the base table. Every trigger must carry the same set of
        // columns the virtual table declares, in order, or FTS's shadow tables drift out of sync.
        try exec("""
        CREATE TRIGGER IF NOT EXISTS screenshots_ai AFTER INSERT ON screenshots BEGIN
            INSERT INTO ocr_fts(rowid, ocr_text, image_labels) VALUES (new.id, new.ocr_text, new.image_labels);
        END;
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS screenshots_ad AFTER DELETE ON screenshots BEGIN
            INSERT INTO ocr_fts(ocr_fts, rowid, ocr_text, image_labels) VALUES('delete', old.id, old.ocr_text, old.image_labels);
        END;
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS screenshots_au AFTER UPDATE ON screenshots BEGIN
            INSERT INTO ocr_fts(ocr_fts, rowid, ocr_text, image_labels) VALUES('delete', old.id, old.ocr_text, old.image_labels);
            INSERT INTO ocr_fts(rowid, ocr_text, image_labels) VALUES (new.id, new.ocr_text, new.image_labels);
        END;
        """)
    }

    // MARK: - Migration

    /// Bring an older database up to the current schema. Each step is guarded so it runs at most
    /// once and is safe on a fresh database too.
    private func migrate() throws {
        // Source tracking: which folder a row came from. ADD COLUMN is instant on SQLite (it does
        // not rewrite existing rows), so this is safe even on a large index.
        if !columnExists(table: "screenshots", column: "source") {
            try exec("ALTER TABLE screenshots ADD COLUMN source TEXT NOT NULL DEFAULT '';")
            // Attribute every pre-existing row to where the index actually came from.
            let escaped = defaultSource.replacingOccurrences(of: "'", with: "''")
            try exec("UPDATE screenshots SET source = '\(escaped)' WHERE source = '';")
        }

        // Image content labels: add the column, then rebuild the FTS table and its triggers to
        // cover the new column. createSchema() only creates the FTS table IF NOT EXISTS, so an
        // older index keeps its single-column FTS until we drop and recreate it here. Existing rows
        // carry no labels (they were indexed before recognition existed). Their files are unchanged,
        // so the resume ledger would skip them forever; we flag a one-time backfill so the next
        // indexing pass reprocesses everything once to add labels, then clears the flag. A fresh
        // database has no pre-existing rows, so it never needs backfill.
        if !columnExists(table: "screenshots", column: "image_labels") {
            try exec("ALTER TABLE screenshots ADD COLUMN image_labels TEXT NOT NULL DEFAULT '';")
            try rebuildLabelAwareFTS()
            if try hasAnyRows() {
                try setUserVersion(Self.needsLabelBackfillVersion)
            }
        }
    }

    /// Schema `user_version` value meaning "existing rows still need image-label backfill." The
    /// indexer reads this to know it should reprocess unchanged files once, then clears it.
    private static let needsLabelBackfillVersion: Int32 = 1

    /// Whether a one-time image-label backfill is pending: an older index gained the labels column
    /// but its existing rows have no labels yet. The indexer consults this to decide whether to
    /// bypass the resume ledger for one full pass.
    public var needsLabelBackfill: Bool {
        (try? sync { try userVersion() == Self.needsLabelBackfillVersion }) ?? false
    }

    /// Clear the backfill flag once every source has been reprocessed with recognition enabled.
    /// Call after an indexing run that ran with the ledger bypassed.
    public func markLabelBackfillComplete() throws {
        try sync { try setUserVersion(0) }
    }

    private func hasAnyRows() throws -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM screenshots LIMIT 1;", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func userVersion() throws -> Int32 {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : 0
    }

    private func setUserVersion(_ value: Int32) throws {
        // PRAGMA does not accept bound parameters; the value is our own constant, never user input.
        try exec("PRAGMA user_version = \(value);")
    }

    /// Drop the OCR-only FTS table and its triggers, recreate them with the image_labels column,
    /// and repopulate from the base table. Called once when migrating an index that predates image
    /// labels. Safe and idempotent: it always leaves a fully populated, label-aware FTS index.
    private func rebuildLabelAwareFTS() throws {
        try exec("DROP TRIGGER IF EXISTS screenshots_ai;")
        try exec("DROP TRIGGER IF EXISTS screenshots_ad;")
        try exec("DROP TRIGGER IF EXISTS screenshots_au;")
        try exec("DROP TABLE IF EXISTS ocr_fts;")
        // Recreate the table + triggers in their current (two-column) form.
        try createSchema()
        // Repopulate the external-content FTS index from the base table in one pass.
        try exec("INSERT INTO ocr_fts(ocr_fts) VALUES('rebuild');")
    }

    private func columnExists(table: String, column: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            // Column 1 of table_info is the column name.
            if let namePtr = sqlite3_column_text(stmt, 1), String(cString: namePtr) == column {
                return true
            }
        }
        return false
    }

    // MARK: - Resume ledger

    /// Path -> modified time for everything already indexed. The indexer skips files
    /// whose path and modified time already match, so re-runs are near-instant.
    public func indexedFingerprints() throws -> [String: Double] {
        try sync {
            var result: [String: Double] = [:]
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT path, modified_at FROM screenshots;", -1, &stmt, nil) == SQLITE_OK else {
                throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = String(cString: sqlite3_column_text(stmt, 0))
                let modified = sqlite3_column_double(stmt, 1)
                result[path] = modified
            }
            return result
        }
    }

    /// A snapshot of the library for the empty state. Computed in one pass so it stays cheap
    /// even on a large index; call it when the search field is empty, not on every keystroke.
    public func stats(now: Date) throws -> LibraryStats {
      try sync {
        let weekAgo = now.addingTimeInterval(-60 * 60 * 24 * 7).timeIntervalSince1970
        let monthAgo = now.addingTimeInterval(-60 * 60 * 24 * 30).timeIntervalSince1970

        let sql = """
        SELECT
            COUNT(*),
            MIN(captured_at),
            MAX(captured_at),
            SUM(CASE WHEN captured_at >= ? THEN 1 ELSE 0 END),
            SUM(CASE WHEN captured_at >= ? THEN 1 ELSE 0 END),
            SUM(CASE WHEN signals LIKE '%dark-ui%' THEN 1 ELSE 0 END)
        FROM screenshots;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, weekAgo)
        sqlite3_bind_double(stmt, 2, monthAgo)

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return LibraryStats(total: 0, earliest: nil, latest: nil, thisWeek: 0, thisMonth: 0, darkCount: 0)
        }
        let total = Int(sqlite3_column_int64(stmt, 0))
        // MIN/MAX are NULL on an empty table; guard by column type.
        let earliest = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
        let latest = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
        return LibraryStats(
            total: total,
            earliest: earliest,
            latest: latest,
            thisWeek: Int(sqlite3_column_int64(stmt, 3)),
            thisMonth: Int(sqlite3_column_int64(stmt, 4)),
            darkCount: Int(sqlite3_column_int64(stmt, 5))
        )
      }
    }

    public func count() throws -> Int {
      try sync {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM screenshots;", -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
      }
    }

    /// The most common recognized image labels across the library, each with how many rows carry
    /// it, most frequent first. Powers the "Content" filter menu, which only offers labels the
    /// library actually has. Labels are stored comma-joined per row; SQLite cannot split them, so
    /// we read just the one column and tally in Swift. Reading a single short text column over the
    /// whole table is cheap, and this runs once when the menu opens, not on every keystroke.
    /// - Parameter limit: how many of the top labels to return.
    public func topLabels(limit: Int) throws -> [LabelCount] {
      try sync {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT image_labels FROM screenshots WHERE image_labels != '';", -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var counts: [String: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(stmt, 0) else { continue }
            for label in String(cString: raw).components(separatedBy: ",") where !label.isEmpty {
                counts[label, default: 0] += 1
            }
        }
        return counts
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit)
            .map { LabelCount(label: $0.key, count: $0.value) }
      }
    }

    /// How many indexed rows each source folder has, keyed by source path. Powers the per-source
    /// counts in the Sources panel ("Downloads 3,200").
    public func countsBySource() throws -> [String: Int] {
      try sync {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT source, COUNT(*) FROM screenshots GROUP BY source;", -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var out: [String: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let source = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            out[source] = Int(sqlite3_column_int64(stmt, 1))
        }
        return out
      }
    }

    /// Delete every row belonging to a source folder. Used when a source is removed and the user
    /// wants its index pruned. The embedding cache is invalidated so it reloads without them.
    public func deleteSource(_ source: String) throws {
      try sync {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM screenshots WHERE source = ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, source, -1, Self.SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw IndexError.writeFailed(String(cString: sqlite3_errmsg(db)))
        }
        embeddingCache = nil
      }
    }

    // MARK: - Upsert

    /// Insert or replace one screenshot. Commits immediately (autocommit) so the row
    /// is durable the instant it is written.
    public func upsert(
        path: String,
        filename: String,
        source: String,
        capturedAt: Date,
        modifiedAt: Date,
        analyzed: AnalyzedImage,
        embedding: [Float]?
    ) throws {
      try sync {
        let sql = """
        INSERT INTO screenshots
            (path, filename, source, captured_at, indexed_at, modified_at, width, height, ocr_text, palette, signals, image_labels, embedding)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET
            filename=excluded.filename,
            source=excluded.source,
            captured_at=excluded.captured_at,
            indexed_at=excluded.indexed_at,
            modified_at=excluded.modified_at,
            width=excluded.width,
            height=excluded.height,
            ocr_text=excluded.ocr_text,
            palette=excluded.palette,
            signals=excluded.signals,
            image_labels=excluded.image_labels,
            embedding=excluded.embedding;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, path, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, filename, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, source, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 4, capturedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
        sqlite3_bind_double(stmt, 6, modifiedAt.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 7, Int64(analyzed.width))
        sqlite3_bind_int64(stmt, 8, Int64(analyzed.height))
        sqlite3_bind_text(stmt, 9, analyzed.ocrText, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 10, analyzed.palette.joined(separator: ","), -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 11, analyzed.signals.joined(separator: ","), -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 12, analyzed.imageLabels.joined(separator: ","), -1, Self.SQLITE_TRANSIENT)

        if let embedding {
            _ = embedding.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 13, raw.baseAddress, Int32(raw.count), Self.SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, 13)
        }

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw IndexError.writeFailed(String(cString: sqlite3_errmsg(db)))
        }

        // Keep the in-memory embedding cache current so a freshly indexed (or re-indexed)
        // screenshot is immediately searchable without reloading every row. Only touch the
        // cache once it has been loaded. Resolve the id by path so this is correct for both
        // the INSERT and the ON CONFLICT UPDATE path.
        if embeddingCache != nil, let id = try? id(forPath: path) {
            if let embedding {
                embeddingCache?[id] = embedding
            } else {
                embeddingCache?.removeValue(forKey: id)
            }
        }
      }
    }

    /// Look up a screenshot's id by its unique path, or nil if not present.
    /// Assumes it is already running on the serial queue (called only from `upsert`).
    private func id(forPath path: String) throws -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM screenshots WHERE path = ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, path, -1, Self.SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
    }

    // MARK: - Read for search

    /// Recent screenshots, newest first. Used to browse by filters alone when there is no
    /// text query. `limit` bounds the scan so filtering stays cheap on large libraries.
    func recent(limit: Int) throws -> [Screenshot] {
      try sync {
        let sql = "SELECT id, path, filename, captured_at, indexed_at, width, height, ocr_text, palette, signals, source, modified_at, image_labels FROM screenshots ORDER BY captured_at DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var out: [Screenshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(screenshot(from: stmt))
        }
        return out
      }
    }

    /// Load every id/embedding pair into memory once. Only the raw vectors, no OCR text or
    /// other columns, so the footprint is small (a few hundred floats per row).
    private func loadEmbeddingCache() throws -> [Int64: [Float]] {
        if let cache = embeddingCache { return cache }
        let sql = "SELECT id, embedding FROM screenshots WHERE embedding IS NOT NULL;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var cache: [Int64: [Float]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            if let vec = embedding(from: stmt, column: 1) {
                cache[id] = vec
            }
        }
        embeddingCache = cache
        return cache
    }

    /// Score every cached embedding against `queryVec` and return the best ids by cosine
    /// similarity. Allocates no `Screenshot` objects; the caller hydrates only the winners.
    func topSemanticMatches(queryVec: [Float], limit: Int, floor: Double) throws -> [(id: Int64, score: Double)] {
      try sync {
        let cache = try loadEmbeddingCache()
        var scored: [(Int64, Double)] = []
        scored.reserveCapacity(cache.count)
        for (id, vec) in cache {
            let sim = Embedder.cosine(queryVec, vec)
            if sim > floor { scored.append((id, sim)) }
        }
        scored.sort { $0.1 > $1.1 }
        return Array(scored.prefix(limit))
      }
    }

    /// FTS5 keyword search. Returns matching ids ranked by BM25 (lower rank = better),
    /// which we convert to a positive score.
    /// - Parameter exact: when true, every query word is matched as a whole token with no trailing
    ///   prefix wildcard, so a result must literally contain each word. This backs precision mode,
    ///   where the user does not want partial-word or fuzzy matches.
    func keywordSearch(_ query: String, limit: Int, exact: Bool = false) throws -> [(id: Int64, score: Double)] {
      try sync {
        let sql = "SELECT rowid, bm25(ocr_fts) FROM ocr_fts WHERE ocr_fts MATCH ? ORDER BY bm25(ocr_fts) LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        let ftsQuery = Self.sanitizeFTS(query, exact: exact)
        sqlite3_bind_text(stmt, 1, ftsQuery, -1, Self.SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        // SQLite's bm25() is more negative for a better match, and the query already returns
        // rows best-first. Negate it so the exposed score increases with relevance and, unlike
        // the old 1/(1+|bm25|) squash, preserves the full spread between a page that is about
        // the query and one that merely mentions it in passing.
        var out: [(Int64, Double)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let bm25 = sqlite3_column_double(stmt, 1)
            out.append((id, -bm25))
        }
        return out
      }
    }

    /// Ids whose OCR text contains the query words as a contiguous phrase, using an FTS5 phrase
    /// query. Used to boost screenshots where the query appears verbatim (e.g. a page literally
    /// titled "ID Card") over ones that merely mention the words separately. Only meaningful for
    /// multi-word queries; a single word is trivially its own phrase, so this returns empty then.
    func phraseMatchIDs(_ query: String) throws -> Set<Int64> {
        let words = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard words.count >= 2 else { return [] }

        // A single quoted string of space-separated tokens is an FTS5 phrase (ordered, adjacent).
        let phrase = "\"" + words.joined(separator: " ") + "\""
        return try sync {
            let sql = "SELECT rowid FROM ocr_fts WHERE ocr_fts MATCH ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, phrase, -1, Self.SQLITE_TRANSIENT)

            var out: Set<Int64> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.insert(sqlite3_column_int64(stmt, 0))
            }
            return out
        }
    }

    func screenshot(byId id: Int64) throws -> Screenshot? {
      try sync {
        let sql = "SELECT id, path, filename, captured_at, indexed_at, width, height, ocr_text, palette, signals, source, modified_at, image_labels FROM screenshots WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw IndexError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return screenshot(from: stmt)
      }
    }

    // MARK: - Row decoding

    private func screenshot(from stmt: OpaquePointer?) -> Screenshot {
        let paletteRaw = String(cString: sqlite3_column_text(stmt, 8))
        let signalsRaw = String(cString: sqlite3_column_text(stmt, 9))
        // `source` is appended as the last selected column (index 10) so the earlier indices are
        // unchanged. It may be absent from a statement that does not select it; guard the type.
        let source = sqlite3_column_type(stmt, 10) == SQLITE_TEXT
            ? String(cString: sqlite3_column_text(stmt, 10)) : ""
        // `modified_at` is appended at index 11; absent from statements that do not select it.
        let modifiedAt = sqlite3_column_type(stmt, 11) != SQLITE_NULL
            ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11))
            : Date(timeIntervalSince1970: 0)
        // `image_labels` is appended at index 12; absent from statements that do not select it.
        let labelsRaw = sqlite3_column_type(stmt, 12) == SQLITE_TEXT
            ? String(cString: sqlite3_column_text(stmt, 12)) : ""
        return Screenshot(
            id: sqlite3_column_int64(stmt, 0),
            path: String(cString: sqlite3_column_text(stmt, 1)),
            filename: String(cString: sqlite3_column_text(stmt, 2)),
            source: source,
            capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
            indexedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            modifiedAt: modifiedAt,
            width: Int(sqlite3_column_int64(stmt, 5)),
            height: Int(sqlite3_column_int64(stmt, 6)),
            ocrText: String(cString: sqlite3_column_text(stmt, 7)),
            palette: paletteRaw.isEmpty ? [] : paletteRaw.components(separatedBy: ","),
            signals: signalsRaw.isEmpty ? [] : signalsRaw.components(separatedBy: ","),
            imageLabels: labelsRaw.isEmpty ? [] : labelsRaw.components(separatedBy: ",")
        )
    }

    private func embedding(from stmt: OpaquePointer?, column: Int32) -> [Float]? {
        guard sqlite3_column_type(stmt, column) == SQLITE_BLOB,
              let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, column))
        guard byteCount > 0 else { return nil }
        let floatCount = byteCount / MemoryLayout<Float>.size
        var vec = [Float](repeating: 0, count: floatCount)
        _ = vec.withUnsafeMutableBytes { dest in
            memcpy(dest.baseAddress, bytes, byteCount)
        }
        return vec
    }

    // MARK: - Helpers

    /// Turn arbitrary user text into a safe FTS5 query.
    ///
    /// All words are ANDed, so a two-word query requires both words present. In the default
    /// (recall) mode every word except the last is matched as a whole token; the LAST word is a
    /// prefix term, because the user is very likely still typing it. That combination is what makes
    /// incremental typing behave: "invoice fath" still finds a screenshot whose text has "invoice"
    /// and "Fathom5", instead of collapsing to zero exact matches the moment a partial word appears.
    ///
    /// In `exact` (precision) mode EVERY word is a whole token, including the last: there is no
    /// prefix wildcard, so a result must contain each word literally. The user has signalled they
    /// know the exact term and do not want partial-word matches.
    private static func sanitizeFTS(_ query: String, exact: Bool = false) -> String {
        let words = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return "\"\"" }
        return words.enumerated().map { index, word in
            let isLast = index == words.count - 1
            // Prefix-match the trailing word only in recall mode (mid-typing); never in exact mode.
            return (isLast && !exact) ? "\"\(word)\"*" : "\"\(word)\""
        }.joined(separator: " AND ")
    }

    private func exec(_ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(errorPointer)
            throw IndexError.writeFailed(message)
        }
    }
}

public enum IndexError: Error, CustomStringConvertible {
    case openFailed(String)
    case queryFailed(String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .openFailed(let m): return "Failed to open index: \(m)"
        case .queryFailed(let m): return "Query failed: \(m)"
        case .writeFailed(let m): return "Write failed: \(m)"
        }
    }
}
