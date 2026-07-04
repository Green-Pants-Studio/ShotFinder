import Foundation

/// Extracts the true capture date of a screenshot from its filename.
///
/// This matters because filesystem dates lie: a bulk import or a move resets them
/// all to the same day. Screenshot filenames, by contrast, usually carry the real date,
/// either from macOS ("Screenshot 2025-12-06 at 13.34.30") or from the user's own
/// naming convention ("2023.02 - Implied acceptance", "2024.06 - CFO note").
///
/// Preferring the filename date is a small feature that makes date filtering and
/// "everything from 2023" actually correct, which the filesystem date cannot deliver.
enum DateExtractor {

    /// Try to read a date out of the filename. Returns nil if no recognizable date is present.
    static func date(fromFilename filename: String) -> Date? {
        for pattern in patterns {
            if let date = pattern.match(filename) {
                return date
            }
        }
        return nil
    }

    /// Best available capture date: filename date if present, else the filesystem fallback.
    static func bestDate(filename: String, filesystemDate: Date) -> Date {
        date(fromFilename: filename) ?? filesystemDate
    }

    // MARK: - Patterns, tried in order of specificity

    private struct DatePattern {
        let regex: NSRegularExpression
        let build: ([String]) -> Date?

        init?(_ pattern: String, _ build: @escaping ([String]) -> Date?) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            self.regex = regex
            self.build = build
        }

        func match(_ text: String) -> Date? {
            let range = NSRange(text.startIndex..., in: text)
            guard let m = regex.firstMatch(in: text, range: range) else { return nil }
            var groups: [String] = []
            for i in 1..<m.numberOfRanges {
                guard let r = Range(m.range(at: i), in: text) else { return nil }
                groups.append(String(text[r]))
            }
            return build(groups)
        }
    }

    private static let patterns: [DatePattern] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current

        func makeDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0) -> Date? {
            guard (1970...2100).contains(y), (1...12).contains(mo), (1...31).contains(d) else { return nil }
            var c = DateComponents()
            c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi
            return calendar.date(from: c)
        }

        return [
            // macOS: "Screenshot 2025-12-06 at 13.34.30"
            DatePattern(#"(\d{4})-(\d{2})-(\d{2})\s+at\s+(\d{1,2})[.:](\d{2})"#) { g in
                makeDate(Int(g[0]) ?? 0, Int(g[1]) ?? 0, Int(g[2]) ?? 0, Int(g[3]) ?? 12, Int(g[4]) ?? 0)
            },
            // ISO-ish full date: "2025-12-06" or "2025_12_06"
            DatePattern(#"(\d{4})[-_](\d{2})[-_](\d{2})"#) { g in
                makeDate(Int(g[0]) ?? 0, Int(g[1]) ?? 0, Int(g[2]) ?? 0)
            },
            // User convention with day: "2023.02.15"
            DatePattern(#"(\d{4})\.(\d{2})\.(\d{2})"#) { g in
                makeDate(Int(g[0]) ?? 0, Int(g[1]) ?? 0, Int(g[2]) ?? 0)
            },
            // User convention year+month only: "2023.02", "2024.06" -> first of the month
            DatePattern(#"(?<!\d)(\d{4})\.(\d{2})(?!\.?\d)"#) { g in
                makeDate(Int(g[0]) ?? 0, Int(g[1]) ?? 0, 1)
            },
        ].compactMap { $0 }
    }()
}
