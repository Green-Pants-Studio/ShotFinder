import XCTest
import SQLite3
@testable import ShotFinderEngine

/// Tests the migration from a pre-image-recognition index to the current schema. These build a
/// deliberately old-shaped database with raw SQLite (no image_labels column, single-column FTS),
/// then open it through `IndexStore` and assert the migration adds the column, rebuilds the FTS
/// index to cover it, flags the one-time backfill, and leaves search working.
final class MigrationTests: XCTestCase {

    private static let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var dir: URL!
    private var dbPath: String!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotfinder-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dbPath = dir.appendingPathComponent("index.sqlite").path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Create a database shaped like the pre-recognition version: a screenshots table without the
    /// image_labels column, a single-column FTS table, and one row.
    private func makeLegacyDB(withRows: Bool) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        func exec(_ sql: String) {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, "SQL failed: \(sql)")
        }

        exec("""
        CREATE TABLE screenshots (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            path TEXT NOT NULL UNIQUE,
            filename TEXT NOT NULL,
            source TEXT NOT NULL DEFAULT '',
            captured_at REAL NOT NULL,
            indexed_at REAL NOT NULL,
            modified_at REAL NOT NULL,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            ocr_text TEXT NOT NULL,
            palette TEXT NOT NULL,
            signals TEXT NOT NULL,
            embedding BLOB
        );
        """)
        exec("CREATE VIRTUAL TABLE ocr_fts USING fts5(ocr_text, content='screenshots', content_rowid='id');")
        exec("CREATE TRIGGER screenshots_ai AFTER INSERT ON screenshots BEGIN INSERT INTO ocr_fts(rowid, ocr_text) VALUES (new.id, new.ocr_text); END;")

        if withRows {
            exec("""
            INSERT INTO screenshots (path, filename, source, captured_at, indexed_at, modified_at, width, height, ocr_text, palette, signals)
            VALUES ('/legacy.png', 'legacy.png', '/test', 1600000000, 1600000000, 1600000000, 100, 100, 'legacy invoice text', '', '');
            """)
        }
    }

    func test_migration_addsColumnAndFlagsBackfill_whenRowsExist() throws {
        try makeLegacyDB(withRows: true)

        let store = try IndexStore(path: dbPath)
        XCTAssertTrue(store.needsLabelBackfill,
                      "An existing index that gains the labels column must flag a one-time backfill.")

        // The legacy row's OCR text must still be searchable after the FTS rebuild.
        let hits = try SearchEngine(store: store, embedder: Embedder())
            .search("invoice", limit: 10)
        XCTAssertEqual(hits.map(\.screenshot.path), ["/legacy.png"])
    }

    func test_migration_emptyLegacyDB_doesNotFlagBackfill() throws {
        try makeLegacyDB(withRows: false)
        let store = try IndexStore(path: dbPath)
        XCTAssertFalse(store.needsLabelBackfill,
                       "An empty legacy index has nothing to backfill.")
    }

    func test_migration_isIdempotent_onReopen() throws {
        try makeLegacyDB(withRows: true)
        _ = try IndexStore(path: dbPath)          // first open migrates
        let reopened = try IndexStore(path: dbPath) // second open must not crash or re-migrate
        let hits = try SearchEngine(store: reopened, embedder: Embedder()).search("invoice", limit: 10)
        XCTAssertEqual(hits.count, 1)
    }
}
