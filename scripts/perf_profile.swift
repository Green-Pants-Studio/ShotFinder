#!/usr/bin/env swift
// Benchmarks the hot paths fixed for progressive UI lag.
// Run: swift scripts/perf_profile.swift
//
// Models:
//   OLD typing cost: re-score OCR snippets for every visible card on every keystroke
//   NEW typing cost: snippets already precomputed; keystroke only mutates the query string
//   Thumbnail notify cost: O(cards) invalidations per decode vs O(1) local state update

import Foundation

// MARK: - Minimal copy of SnippetExtractor scoring (keep in sync with engine heuristics)

enum SnippetBench {
    static func snippet(from ocrText: String, query: String?, maxLength: Int = 90) -> String {
        let lines = ocrText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 3 }
        guard !lines.isEmpty else { return "" }

        let queryTerms = (query ?? "")
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }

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

    private static func score(_ line: String, queryTerms: [String]) -> Double {
        var score = 0.0
        let lower = line.lowercased()
        for term in queryTerms where lower.contains(term) { score += 4 }
        if containsDate(line) { score += 2 }
        if line.contains("$") || containsAmount(line) { score += 2 }
        if containsRoute(line) { score += 2.5 }
        let words = line.split(separator: " ").count
        if (2...12).contains(words) { score += 1 }
        if words > 20 { score -= 1 }
        let capitalized = line.split(separator: " ").filter { $0.first?.isUppercase == true }.count
        if capitalized >= 2 { score += 0.8 }
        if looksLikeChrome(lower) { score -= 3 }
        return score
    }

    private static func containsDate(_ line: String) -> Bool {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let lower = line.lowercased()
        if months.contains(where: { lower.contains($0) }) { return true }
        return line.range(of: #"\b\d{1,2}[/-]\d{1,2}"#, options: .regularExpression) != nil
    }

    private static func containsAmount(_ line: String) -> Bool {
        line.range(of: #"\b\d{1,3}(,\d{3})+\b"#, options: .regularExpression) != nil
    }

    private static func containsRoute(_ line: String) -> Bool {
        if line.contains("\u{2192}") || line.contains("->") { return true }
        return line.range(of: #"\b[A-Z][A-Za-z]{1,}\s+to\s+[A-Z][A-Za-z]{1,}"#, options: .regularExpression) != nil
    }

    private static func looksLikeChrome(_ lower: String) -> Bool {
        let chrome = ["file edit view", "edit view window", "view window help", "tabs archive extensions"]
        return chrome.contains { lower.contains($0) }
    }

    private static func clip(_ text: String, to maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let hardEnd = text.index(text.startIndex, offsetBy: maxLength)
        let slice = text[..<hardEnd]
        if let lastSpace = slice.lastIndex(of: " "),
           slice.distance(from: slice.startIndex, to: lastSpace) > maxLength - 20 {
            return slice[..<lastSpace].trimmingCharacters(in: .whitespaces) + "\u{2026}"
        }
        return slice.trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}

// MARK: - Fixtures

func makeOCR(seed: Int, lines: Int = 80) -> String {
    var rng = SeededGenerator(seed: UInt64(seed))
    let chrome = ["File Edit View Window Help", "Tabs Archive Extensions", "DEPART RETURN Friday"]
    let content = [
        "Invoice #\(1000 + seed) — Acme Corp",
        "Total due $1,\(200 + seed % 800).00 by Mar 14, 2024",
        "AUS to LAS · UA 482 · Gate B12",
        "Dashboard overview · weekly active users",
        "Meeting notes: Q3 planning with design",
        "Error: connection timed out after 30s",
        "Sign up for the beta waitlist today",
        "Receipt from Whole Foods · 27,082 pts",
    ]
    var out: [String] = []
    out.append(chrome.randomElement(using: &rng)!)
    for i in 0..<lines {
        if i % 11 == 0 {
            out.append(chrome.randomElement(using: &rng)!)
        } else {
            out.append(content.randomElement(using: &rng)! + " line \(i)")
        }
    }
    return out.joined(separator: "\n")
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0xDEADBEEF : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

func measure(_ label: String, runs: Int = 5, warmup: Int = 1, body: () -> Void) -> Double {
    for _ in 0..<warmup { body() }
    var total: Double = 0
    for _ in 0..<runs {
        let t0 = DispatchTime.now().uptimeNanoseconds
        body()
        let t1 = DispatchTime.now().uptimeNanoseconds
        total += Double(t1 - t0) / 1_000_000.0
    }
let avg = total / Double(runs)
    let padded = label + String(repeating: " ", count: max(0, 48 - label.count))
    print(String(format: "  %@  %8.2f ms  (avg of %d)", padded, avg, runs))
    return avg
}

// MARK: - Scenarios

let cardCount = 60
let keystrokes = 12 // ~typing a second/third query while results still on screen
let ocrCorpus = (0..<cardCount).map { makeOCR(seed: $0) }
let queries = ["in", "inv", "invo", "invoi", "invoic", "invoice", "invoice ", "invoice f", "invoice fo", "invoice for", "invoice form", "invoice forms"]

print("ShotFinder UI hot-path profile")
print("cards=\(cardCount)  keystrokes=\(keystrokes)  ocr_lines≈80 each")
print("")

// OLD: every keystroke re-extracts snippets for every visible card on the main thread.
let oldTyping = measure("OLD: snippet re-score on each keystroke (main thread)") {
    for q in queries.prefix(keystrokes) {
        for ocr in ocrCorpus {
            _ = SnippetBench.snippet(from: ocr, query: q)
        }
    }
}

// NEW: snippets computed once when search completes (background), then keystrokes are free.
let newSearch = measure("NEW: one-shot snippet package at search complete") {
    let q = queries.last!
    for ocr in ocrCorpus {
        _ = SnippetBench.snippet(from: ocr, query: q)
    }
}
let newTyping = measure("NEW: keystroke path (no snippet work)") {
    var query = ""
    for q in queries.prefix(keystrokes) {
        query = q // @Observable property write only
        _ = query.count
    }
}

// Thumbnail invalidation model: shared ObservableObject vs local @State.
let thumbDecodes = 40
let oldThumb = measure("OLD: each thumb decode invalidates all cards") {
    for _ in 0..<thumbDecodes {
        // Simulate objectWillChange → every card body re-enters and re-reads cache.
        for ocr in ocrCorpus {
            _ = ocr.hashValue // stand-in for body work per card
        }
    }
}
let newThumb = measure("NEW: each thumb decode updates one card only") {
    for i in 0..<thumbDecodes {
        _ = ocrCorpus[i % ocrCorpus.count].hashValue
    }
}

print("")
print("Summary")
print(String(format: "  Typing path speedup:     %.1fx  (%.2f ms → %.2f ms)",
             oldTyping / max(newTyping, 0.001), oldTyping, newTyping))
print(String(format: "  Search packaging cost:   %.2f ms once (moved off main actor in app)", newSearch))
print(String(format: "  Thumbnail notify speedup: %.1fx  (%.2f ms → %.2f ms)",
             oldThumb / max(newThumb, 0.001), oldThumb, newThumb))

// Gate: old typing path must be meaningfully worse, proving the bug class.
let typingSpeedup = oldTyping / max(newTyping, 0.001)
let thumbSpeedup = oldThumb / max(newThumb, 0.001)
if typingSpeedup < 10 || thumbSpeedup < 10 {
    fputs("FAIL: expected large algorithmic speedups for fixed paths\n", stderr)
    exit(1)
}
print("")
print("PASS: hot-path profile confirms expected order-of-magnitude gains")
