import XCTest
@testable import ShotFinderEngine

/// Tests filename date parsing, which is what makes date filtering correct when filesystem dates
/// have been reset by a bulk import or move. Pure and deterministic.
final class DateExtractorTests: XCTestCase {

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }

    private func components(_ date: Date?) -> (y: Int, mo: Int, d: Int)? {
        guard let date else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let mo = c.month, let d = c.day else { return nil }
        return (y, mo, d)
    }

    func test_macOSScreenshotFormat() {
        let date = DateExtractor.date(fromFilename: "Screenshot 2025-12-06 at 13.34.30.png")
        XCTAssertEqual(components(date).map { [$0.y, $0.mo, $0.d] }, [2025, 12, 6])
    }

    func test_isoDateWithUnderscores() {
        let date = DateExtractor.date(fromFilename: "capture_2024_03_09.png")
        XCTAssertEqual(components(date).map { [$0.y, $0.mo, $0.d] }, [2024, 3, 9])
    }

    func test_userConventionWithDay() {
        let date = DateExtractor.date(fromFilename: "2023.02.15 - implied acceptance.png")
        XCTAssertEqual(components(date).map { [$0.y, $0.mo, $0.d] }, [2023, 2, 15])
    }

    func test_userConventionYearMonthOnly_usesFirstOfMonth() {
        let date = DateExtractor.date(fromFilename: "2024.06 - CFO note.png")
        XCTAssertEqual(components(date).map { [$0.y, $0.mo, $0.d] }, [2024, 6, 1])
    }

    func test_noRecognizableDateReturnsNil() {
        XCTAssertNil(DateExtractor.date(fromFilename: "random screenshot.png"))
        XCTAssertNil(DateExtractor.date(fromFilename: "IMG_4821.png"))
    }

    func test_invalidMonthOrDayRejected() {
        // Month 13 / day 40 must not produce a bogus date.
        XCTAssertNil(DateExtractor.date(fromFilename: "2024-13-40.png"))
    }

    func test_bestDateFallsBackToFilesystemWhenNoFilenameDate() {
        let fsDate = Date(timeIntervalSince1970: 1_700_000_000)
        let result = DateExtractor.bestDate(filename: "no date here.png", filesystemDate: fsDate)
        XCTAssertEqual(result, fsDate)
    }

    func test_bestDatePrefersFilenameOverFilesystem() {
        let fsDate = Date(timeIntervalSince1970: 1_700_000_000)
        let result = DateExtractor.bestDate(filename: "2023.02.15.png", filesystemDate: fsDate)
        XCTAssertEqual(components(result).map { [$0.y, $0.mo, $0.d] }, [2023, 2, 15])
        XCTAssertNotEqual(result, fsDate)
    }
}
