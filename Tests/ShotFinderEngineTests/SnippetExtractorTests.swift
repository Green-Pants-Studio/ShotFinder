import XCTest
@testable import ShotFinderEngine

/// Tests the "most informative line" heuristic that turns raw OCR into a scannable one-liner.
/// These are pure and deterministic: no database, no I/O.
final class SnippetExtractorTests: XCTestCase {

    func test_prefersTravelRouteOverChrome() {
        let ocr = """
        Zoom Workplace | Meeting | View | Edit | Window | Help
        Austin, TX to Baltimore, MD
        ON TIME
        """
        let snippet = SnippetExtractor.snippet(from: ocr)
        XCTAssertEqual(snippet, "Austin, TX to Baltimore, MD")
    }

    func test_prefersLineContainingTheQuery() {
        let ocr = """
        Some heading line here
        Total paid $24.00
        Invoice number 10041 due soon
        """
        let snippet = SnippetExtractor.snippet(from: ocr, query: "invoice")
        XCTAssertTrue(snippet.lowercased().contains("invoice"),
                      "Snippet should surface the line matching the query, got: \(snippet)")
    }

    func test_penalizesMenuBarChrome() {
        let ocr = """
        File Edit View Window Help
        Quarterly revenue grew to $1,240,000
        """
        let snippet = SnippetExtractor.snippet(from: ocr)
        XCTAssertFalse(snippet.hasPrefix("File Edit View"),
                       "Menu-bar chrome should not win over real content")
    }

    func test_emptyOCRYieldsEmptySnippet() {
        XCTAssertEqual(SnippetExtractor.snippet(from: ""), "")
        XCTAssertEqual(SnippetExtractor.snippet(from: "   \n  \n"), "")
    }

    func test_clipsLongLineOnWordBoundary() {
        let long = String(repeating: "word ", count: 60)
        let snippet = SnippetExtractor.snippet(from: long, maxLength: 40)
        XCTAssertLessThanOrEqual(snippet.count, 42, "Should clip near the limit")
        XCTAssertTrue(snippet.hasSuffix("\u{2026}"), "Clipped snippet should end with an ellipsis")
        XCTAssertFalse(snippet.contains("wor\u{2026}"), "Should not slice mid-word")
    }

    func test_shortLinesBelowThreeCharsAreIgnored() {
        let ocr = """
        ok
        A meaningful heading line
        """
        let snippet = SnippetExtractor.snippet(from: ocr)
        XCTAssertEqual(snippet, "A meaningful heading line")
    }
}
