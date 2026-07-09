import XCTest
@testable import ShotFinderEngine

/// Tests that file analyzers fail closed on hostile or malformed input: they never crash, never
/// read an unbounded amount into memory, and return nil rather than garbage.
final class AnalyzerHardeningTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf-harden-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func test_textAnalyzer_boundsHugeFile() throws {
        // A 5 MB text file; the analyzer must cap what it keeps, not choke or return megabytes.
        let big = String(repeating: "lorem ipsum dolor sit amet ", count: 200_000)
        let url = try write("huge.txt", Data(big.utf8))
        let result = ImageAnalyzerHarness.analyze(url)
        XCTAssertNotNil(result)
        XCTAssertLessThanOrEqual(result!.ocrText.count, 20_000,
                                 "TextAnalyzer must cap extracted characters")
    }

    func test_textAnalyzer_emptyFileReturnsNil() throws {
        let url = try write("empty.txt", Data())
        XCTAssertNil(ImageAnalyzerHarness.analyze(url))
    }

    func test_textAnalyzer_whitespaceOnlyReturnsNil() throws {
        let url = try write("ws.md", Data("   \n\t \n".utf8))
        XCTAssertNil(ImageAnalyzerHarness.analyze(url))
    }

    func test_analyzer_unhandledExtensionReturnsNil() throws {
        // A file the registry has no analyzer for must be skipped, not force-read.
        let url = try write("archive.zip", Data(repeating: 0xFF, count: 1024))
        XCTAssertNil(AnalyzerRegistry.analyze(url: url))
        XCTAssertFalse(AnalyzerRegistry.canIndex(url))
    }

    func test_pdfAnalyzer_garbageFileReturnsNil() throws {
        // A .pdf extension over non-PDF bytes must fail closed, not crash.
        let url = try write("fake.pdf", Data("not a real pdf at all".utf8))
        XCTAssertNil(AnalyzerRegistry.analyze(url: url))
    }

    func test_documentAnalyzer_garbageDocxReturnsNil() throws {
        // A .docx that is not a valid zip must fail closed.
        let url = try write("fake.docx", Data(repeating: 0x00, count: 4096))
        XCTAssertNil(AnalyzerRegistry.analyze(url: url))
    }
}

/// Small indirection so the tests can call the text path through the registry, which is the real
/// dispatch users hit. Kept as a named harness for readability.
private enum ImageAnalyzerHarness {
    static func analyze(_ url: URL) -> AnalyzedImage? {
        AnalyzerRegistry.analyze(url: url)
    }
}
