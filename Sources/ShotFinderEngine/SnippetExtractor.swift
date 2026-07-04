import Foundation

/// Turns a screenshot's raw OCR text into a short, informative one-liner for result cards.
///
/// The naive "first 70 characters" often lands on UI chrome ("DEPART RETURN Friday", "File Edit
/// View"). This instead scores each line and returns the most informative one, optionally biased
/// toward lines that contain the search query. It is pure text heuristics: free, instant, offline,
/// no model. A future LLM-based summary can slot in alongside this without changing callers.
public enum SnippetExtractor {

    /// Produce a display snippet from OCR text. When `query` is provided, lines containing the
    /// query terms are favored so the snippet shows *why* the screenshot matched.
    public static func snippet(from ocrText: String, query: String? = nil, maxLength: Int = 90) -> String {
        let lines = ocrText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 3 }

        guard !lines.isEmpty else { return "" }

        let queryTerms = (query ?? "")
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }

        // Score each line; keep the best. Ties break toward earlier lines (usually the title).
        var best = lines[0]
        var bestScore = -Double.greatestFiniteMagnitude
        for (index, line) in lines.enumerated() {
            let score = score(line, queryTerms: queryTerms) - Double(index) * 0.15
            if score > bestScore {
                bestScore = score
                best = line
            }
        }

        return clip(best, to: maxLength)
    }

    // MARK: - Scoring

    /// Heuristic "how informative is this line" score. Higher is better.
    private static func score(_ line: String, queryTerms: [String]) -> Double {
        var score = 0.0
        let lower = line.lowercased()

        // Query presence is the strongest signal: show the user why this matched.
        for term in queryTerms where lower.contains(term) {
            score += 4
        }

        // Content signals that a line carries real meaning rather than UI chrome.
        if containsDate(line) { score += 2 }
        if line.contains("$") || containsAmount(line) { score += 2 }
        if containsRoute(line) { score += 2.5 }         // "AUS to LAS", "AUS -> LAS"

        // Prefer lines with a healthy word count but not a giant paragraph.
        let words = line.split(separator: " ").count
        if (2...12).contains(words) { score += 1 }
        if words > 20 { score -= 1 }

        // Title-like capitalization (several capitalized words) suggests a heading.
        let capitalized = line.split(separator: " ").filter { $0.first?.isUppercase == true }.count
        if capitalized >= 2 { score += 0.8 }

        // Penalize lines that look like app menu bars / OS chrome.
        if looksLikeChrome(lower) { score -= 3 }

        return score
    }

    private static func containsDate(_ line: String) -> Bool {
        // Month names or numeric dates like 11/22 or 2025-11-13.
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let lower = line.lowercased()
        if months.contains(where: { lower.contains($0) }) { return true }
        return line.range(of: #"\b\d{1,2}[/-]\d{1,2}"#, options: .regularExpression) != nil
    }

    private static func containsAmount(_ line: String) -> Bool {
        // Numbers with thousands separators or "pts"/"USD" nearby, e.g. "27,082 pts".
        line.range(of: #"\b\d{1,3}(,\d{3})+\b"#, options: .regularExpression) != nil
    }

    private static func containsRoute(_ line: String) -> Bool {
        // Travel-style routes: an arrow, or "X to Y" between short uppercase codes / place names.
        if line.contains("\u{2192}") || line.contains("->") { return true }
        return line.range(of: #"\b[A-Z][A-Za-z]{1,}\s+to\s+[A-Z][A-Za-z]{1,}"#, options: .regularExpression) != nil
    }

    private static func looksLikeChrome(_ lower: String) -> Bool {
        // Common menu-bar / OS-chrome fragments that carry no content.
        let chrome = ["file edit view", "edit view window", "view window help", "tabs archive extensions"]
        return chrome.contains { lower.contains($0) }
    }

    // MARK: - Clipping

    private static func clip(_ text: String, to maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        // Cut on a word boundary near the limit so we do not slice a word in half.
        let hardEnd = text.index(text.startIndex, offsetBy: maxLength)
        let slice = text[..<hardEnd]
        if let lastSpace = slice.lastIndex(of: " "), slice.distance(from: slice.startIndex, to: lastSpace) > maxLength - 20 {
            return slice[..<lastSpace].trimmingCharacters(in: .whitespaces) + "\u{2026}"
        }
        return slice.trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}
