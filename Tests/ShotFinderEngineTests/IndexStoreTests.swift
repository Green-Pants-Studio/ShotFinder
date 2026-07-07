import XCTest
@testable import ShotFinderEngine

/// Tests for the index store and search, exercised through the same public surface the app uses.
/// Each test opens a throwaway on-disk database in a unique temp directory and deletes it after,
/// so nothing touches the user's real index and tests never share state.
final class IndexStoreTests: XCTestCase {

    private var dir: URL!
    private var store: IndexStore!
    private var embedder: Embedder!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotfinder-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = try IndexStore(path: dir.appendingPathComponent("index.sqlite").path)
        embedder = Embedder()
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Helpers

    private func analyzed(ocr: String, labels: [String] = []) -> AnalyzedImage {
        AnalyzedImage(ocrText: ocr, width: 100, height: 100, palette: [], signals: [], imageLabels: labels)
    }

    @discardableResult
    private func insert(path: String, ocr: String, labels: [String] = []) throws -> String {
        try store.upsert(
            path: path,
            filename: (path as NSString).lastPathComponent,
            source: "/test",
            capturedAt: Date(timeIntervalSince1970: 1_600_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_600_000_000),
            analyzed: analyzed(ocr: ocr, labels: labels),
            embedding: embedder.vector(for: ocr.isEmpty ? labels.joined(separator: ", ") : ocr)
        )
        return path
    }

    private func search(_ q: String, exact: Bool = false, filters: SearchFilters = SearchFilters()) throws -> [SearchHit] {
        try SearchEngine(store: store, embedder: embedder).search(q, filters: filters, exact: exact, limit: 50)
    }

    // MARK: - Round-trip

    func test_upsert_thenSearch_findsByOcrText() throws {
        try insert(path: "/a.png", ocr: "Quarterly invoice total due")
        let hits = try search("invoice")
        XCTAssertEqual(hits.map(\.screenshot.path), ["/a.png"])
    }

    func test_search_findsByImageLabel_whenNoText() throws {
        try insert(path: "/beach.png", ocr: "", labels: ["beach", "ocean", "sky"])
        let hits = try search("beach")
        XCTAssertEqual(hits.first?.screenshot.path, "/beach.png",
                       "A wordless photo must be findable by its recognized label.")
    }

    func test_labelsSurviveRoundTrip() throws {
        try insert(path: "/dog.png", ocr: "", labels: ["dog", "animal", "grass"])
        let hit = try XCTUnwrap(try search("dog").first)
        XCTAssertEqual(hit.screenshot.imageLabels, ["dog", "animal", "grass"])
    }

    // MARK: - Content label filter

    func test_imageLabelFilter_keepsOnlyMatchingLabel() throws {
        try insert(path: "/food.png", ocr: "menu", labels: ["food", "plate"])
        try insert(path: "/car.png", ocr: "menu", labels: ["vehicle", "road"])
        var filters = SearchFilters()
        filters.imageLabel = "food"
        let hits = try search("menu", filters: filters)
        XCTAssertEqual(hits.map(\.screenshot.path), ["/food.png"])
    }

    func test_imageLabelFilter_isExactTokenNotSubstring() throws {
        try insert(path: "/x.png", ocr: "menu", labels: ["seafood"])
        var filters = SearchFilters()
        filters.imageLabel = "food"
        XCTAssertTrue(try search("menu", filters: filters).isEmpty,
                      "'food' must not match the label 'seafood'.")
    }

    // MARK: - topLabels

    func test_topLabels_countsAndOrdersByFrequency() throws {
        try insert(path: "/1.png", ocr: "", labels: ["sky", "water"])
        try insert(path: "/2.png", ocr: "", labels: ["sky", "rocks"])
        try insert(path: "/3.png", ocr: "", labels: ["sky"])
        let top = try store.topLabels(limit: 10)
        XCTAssertEqual(top.first?.label, "sky")
        XCTAssertEqual(top.first?.count, 3)
    }

    // MARK: - Exact / precision mode

    func test_exactMode_dropsPrefixWildcard() throws {
        try insert(path: "/full.png", ocr: "mindmap of the plan")
        try insert(path: "/partial.png", ocr: "mindmapping session notes")
        // Recall mode: the trailing word is a prefix, so "mindmap" reaches "mindmapping".
        let recall = try search("mindmap").map(\.screenshot.path)
        XCTAssertTrue(recall.contains("/partial.png"))
        // Exact mode: whole-token only, so "mindmapping" is excluded.
        let exact = try search("mindmap", exact: true).map(\.screenshot.path)
        XCTAssertTrue(exact.contains("/full.png"))
        XCTAssertFalse(exact.contains("/partial.png"))
    }

    func test_quotedPhrase_requiresVerbatimOrder() throws {
        try insert(path: "/phrase.png", ocr: "please show your insurance card here")
        try insert(path: "/scattered.png", ocr: "the card is proof of insurance")
        // Unquoted: both words present anywhere qualifies, so both match.
        XCTAssertEqual(Set(try search("insurance card").map(\.screenshot.path)),
                       ["/phrase.png", "/scattered.png"])
        // Quoted: only the verbatim contiguous phrase qualifies.
        XCTAssertEqual(try search("\"insurance card\"").map(\.screenshot.path), ["/phrase.png"])
    }

    // MARK: - FTS trigger sync

    func test_reindexingSamePath_updatesFTS_noStaleMatch() throws {
        try insert(path: "/note.png", ocr: "alpha beta")
        // Assert on the KEYWORD tier specifically. Exact mode isolates FTS from the semantic tier,
        // which on a one-row index can loosely match anything and would mask a stale-index bug.
        XCTAssertEqual(try search("alpha", exact: true).filter(\.matchedKeyword).count, 1)
        // Re-upsert the same path with new text: the FTS update trigger must drop the old terms.
        try insert(path: "/note.png", ocr: "gamma delta")
        XCTAssertTrue(try search("alpha", exact: true).filter(\.matchedKeyword).isEmpty,
                      "Old OCR text must not linger in the FTS index after re-upsert.")
        XCTAssertEqual(try search("gamma", exact: true).filter(\.matchedKeyword).count, 1)
    }

    // MARK: - Backfill flag

    func test_freshIndex_doesNotNeedBackfill() {
        XCTAssertFalse(store.needsLabelBackfill,
                       "A database created at the current schema labels rows at index time.")
    }
}
