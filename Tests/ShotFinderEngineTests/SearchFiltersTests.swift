import XCTest
@testable import ShotFinderEngine

/// Tests the pure `SearchFilters.matches` predicate and `ColorBucket` color matching. No I/O.
final class SearchFiltersTests: XCTestCase {

    // A screenshot fixture with sensible defaults, overridable per test.
    private func shot(
        path: String = "/Users/x/Screenshots/a.png",
        source: String = "/Users/x/Screenshots",
        capturedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        signals: [String] = ["light-ui"],
        palette: [String] = [],
        imageLabels: [String] = []
    ) -> Screenshot {
        Screenshot(
            id: 1, path: path, filename: (path as NSString).lastPathComponent,
            source: source, capturedAt: capturedAt, indexedAt: capturedAt,
            width: 100, height: 100, ocrText: "", palette: palette,
            signals: signals, imageLabels: imageLabels
        )
    }

    func test_emptyFilterMatchesEverything() {
        XCTAssertTrue(SearchFilters().matches(shot()))
        XCTAssertTrue(SearchFilters().isEmpty)
    }

    func test_allowedSourcesHidesDisabledSource_butDoesNotCountAsUserFilter() {
        var f = SearchFilters()
        f.allowedSources = ["/Users/x/Downloads"]
        XCTAssertFalse(f.matches(shot(source: "/Users/x/Screenshots")))
        XCTAssertTrue(f.matches(shot(source: "/Users/x/Downloads")))
        // allowedSources is a visibility rule, not a user filter, so isEmpty stays true.
        XCTAssertTrue(f.isEmpty)
    }

    func test_sourceFilterIsAUserFilter() {
        var f = SearchFilters()
        f.source = "/Users/x/Downloads"
        XCTAssertFalse(f.isEmpty)
        XCTAssertTrue(f.matches(shot(source: "/Users/x/Downloads")))
        XCTAssertFalse(f.matches(shot(source: "/Users/x/Screenshots")))
    }

    func test_uiModeFilter() {
        var f = SearchFilters(); f.uiMode = .dark
        XCTAssertTrue(f.matches(shot(signals: ["dark-ui"])))
        XCTAssertFalse(f.matches(shot(signals: ["light-ui"])))
    }

    func test_dateRangeFilter() {
        let anchor = Date(timeIntervalSince1970: 1_700_000_000)
        var f = SearchFilters(); f.capturedAfter = anchor
        XCTAssertTrue(f.matches(shot(capturedAt: anchor.addingTimeInterval(60))))
        XCTAssertFalse(f.matches(shot(capturedAt: anchor.addingTimeInterval(-60))))
    }

    func test_fileKindFilter() {
        var f = SearchFilters(); f.fileKind = .pdf
        XCTAssertTrue(f.matches(shot(path: "/x/a.pdf")))
        XCTAssertFalse(f.matches(shot(path: "/x/a.png")))
    }

    func test_imageLabelFilter() {
        var f = SearchFilters(); f.imageLabel = "beach"
        XCTAssertTrue(f.matches(shot(imageLabels: ["beach", "ocean"])))
        XCTAssertFalse(f.matches(shot(imageLabels: ["dog"])))
    }

    func test_filtersCombineWithAnd() {
        var f = SearchFilters(); f.uiMode = .dark; f.fileKind = .image
        XCTAssertTrue(f.matches(shot(path: "/x/a.png", signals: ["dark-ui"])))
        XCTAssertFalse(f.matches(shot(path: "/x/a.pdf", signals: ["dark-ui"])), "wrong kind")
        XCTAssertFalse(f.matches(shot(path: "/x/a.png", signals: ["light-ui"])), "wrong ui")
    }

    // MARK: - ColorBucket

    func test_colorBucketMatchesNearAnchor() {
        // Pure blue is close to the blue anchor (45,110,230).
        XCTAssertTrue(ColorBucket.blue.matches(palette: ["#2E6EE6"]))
        XCTAssertFalse(ColorBucket.blue.matches(palette: ["#E63E3E"]), "red is not blue")
    }

    func test_grayMatchesLowSaturation() {
        XCTAssertTrue(ColorBucket.gray.matches(palette: ["#808080"]))
        XCTAssertFalse(ColorBucket.gray.matches(palette: ["#E63E3E"]), "saturated red is not gray")
    }

    func test_malformedHexIsIgnored() {
        XCTAssertFalse(ColorBucket.blue.matches(palette: ["nothex", "#12"]))
    }
}
