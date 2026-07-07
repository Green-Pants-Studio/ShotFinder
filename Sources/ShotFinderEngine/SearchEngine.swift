import Foundation

/// Runs a query through both retrieval paths and merges them into one ranked list.
///
///   - Keyword (FTS5): exact recall. "invoice" finds every screenshot literally containing it.
///   - Semantic (embeddings): fuzzy recall. "mindmaps" finds node diagrams with no shared words.
///
/// The merged score blends both so a single search box serves both intents.
public final class SearchEngine {

    private let store: IndexStore
    private let embedder: Embedder

    /// Semantic similarity below this is treated as noise and dropped. Set high enough that a
    /// screenshot reaches the "Related" tier only when it genuinely resembles the query. When a
    /// query has no real semantic neighbors (e.g. it contains a made-up token like "fathom5"),
    /// nothing clears this bar and the Related tier is simply empty, which is the honest answer.
    private let relatedFloor = 0.45

    /// The most Related (semantic-only) hits we ever show. A hard cap so a vague query can never
    /// bury the exact matches under a wall of loosely-associated screenshots.
    private let maxRelated = 24

    /// Multiplier applied to a hit's keyword score when the query appears as a verbatim phrase.
    /// 1.5 is enough to lift a true "titled with the query" page past a text-dense near-match
    /// without letting phrase presence alone dominate a genuinely more relevant result.
    private let phraseBoost = 1.5

    /// The recency tiebreak's maximum contribution, as a fraction of a tier's score spread. At
    /// 0.15, the newest hit gains at most 15% of the gap between the tier's best and worst score,
    /// so it reorders near-ties but never overturns a clear relevance winner.
    private let recencyTiebreakFraction = 0.15

    /// Captures newer than this (in seconds) get the full recency bonus, tapering to zero for
    /// older ones. One year: recent screenshots feel "fresh," ancient ones do not jockey on age.
    private let recencyWindow: TimeInterval = 60 * 60 * 24 * 365

    public init(store: IndexStore, embedder: Embedder) {
        self.store = store
        self.embedder = embedder
    }

    public func search(
        _ query: String,
        filters: SearchFilters = SearchFilters(),
        sort: SortMode = .relevance,
        exact: Bool = false,
        limit: Int = 50
    ) throws -> [SearchHit] {
        let rawTrimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // A fully quoted query ("insurance card") is an explicit request for a verbatim phrase, and
        // is treated as precision mode even if the Exact toggle is off. Strip the surrounding
        // quotes to get the terms; the presence of quotes is what turns on exact behavior.
        let quoted = Self.isQuotedPhrase(rawTrimmed)
        let trimmed = quoted ? Self.stripQuotes(rawTrimmed) : rawTrimmed
        // Precision mode: no semantic tier, no prefix-wildcard, results must literally contain the
        // terms. Triggered by the Exact toggle OR by a quoted query.
        let isExact = exact || quoted

        // No text but active filters: browse the library by date and filter it. This makes
        // "all my dark screenshots from last week" a first-class query with no search terms.
        guard !trimmed.isEmpty else {
            guard !filters.isEmpty else { return [] }
            let recent = try store.recent(limit: max(limit * 8, 400))
            return recent
                .filter { filters.matches($0) }
                .prefix(limit)
                .map { SearchHit(screenshot: $0, score: 0, matchedKeyword: false, matchedSemantic: false, tier: .exact) }
        }

        // Path 1: keyword. Everything here contains the query text, so it forms the exact tier.
        var keywordScores: [Int64: Double] = [:]
        for hit in try store.keywordSearch(trimmed, limit: limit * 4, exact: isExact) {
            keywordScores[hit.id] = hit.score
        }

        // Screenshots that contain the query as a verbatim phrase get a relevance boost. This
        // is what lifts a page that literally reads "ID Card" above a long email that merely
        // repeats the words "insurance" and "card" separately: BM25 rewards raw term frequency,
        // but a contiguous phrase is a much stronger signal that the page is *about* the query.
        // In precision mode a quoted phrase is not just boosted but REQUIRED: results are filtered
        // down to the verbatim-phrase matches, so "similar wording" never leaks in.
        let phraseIDs = try store.phraseMatchIDs(trimmed)
        if isExact && quoted && !phraseIDs.isEmpty {
            keywordScores = keywordScores.filter { phraseIDs.contains($0.key) }
        }
        for id in phraseIDs where keywordScores[id] != nil {
            keywordScores[id]! *= phraseBoost
        }

        // Path 2: semantic. Skipped entirely in precision mode: the user asked for literal matches
        // only, so fuzzy meaning-based results would be exactly the noise they are trying to avoid.
        // Otherwise, only run it when the query is worth embedding (a real word or phrase, not a
        // fragment mid-typing). Even then, this sentence embedder assigns a deceptively high
        // absolute cosine (~0.6) to nearly everything when the query is an odd token blob like
        // "invoice fathom5", so an absolute floor cannot tell signal from noise. We instead reject
        // the whole semantic set when its scores are flat: if the best match barely beats the
        // median, the query has no real neighbors and Related stays empty.
        var semanticScores: [Int64: Double] = [:]
        if !isExact, shouldRunSemantic(for: trimmed), let queryVec = embedder.vector(for: trimmed) {
            let matches = try store.topSemanticMatches(queryVec: queryVec, limit: maxRelated, floor: relatedFloor)
            if hasRealSemanticSignal(matches) {
                for match in matches {
                    semanticScores[match.id] = match.score
                }
            }
        }

        // Assign each hit to a tier. Containing the query text (keyword match) is exact and
        // always outranks a purely semantic resemblance, regardless of raw scores. This is the
        // structural fix for "the word invoice is on screen" burying under "feels financial".
        let allIds = Set(keywordScores.keys).union(semanticScores.keys)
        var hits: [SearchHit] = []
        hits.reserveCapacity(allIds.count)
        for id in allIds {
            guard let shot = try store.screenshot(byId: id) else { continue }
            guard filters.matches(shot) else { continue }
            let matchedKeyword = keywordScores[id] != nil
            // Within a tier, score by that tier's own signal so ordering is meaningful:
            // exact hits rank by BM25 relevance, related hits by semantic similarity.
            let score = matchedKeyword ? (keywordScores[id] ?? 0) : (semanticScores[id] ?? 0)
            hits.append(SearchHit(
                screenshot: shot,
                score: score,
                matchedKeyword: matchedKeyword,
                matchedSemantic: semanticScores[id] != nil,
                tier: matchedKeyword ? .exact : .related
            ))
        }

        // Recency tiebreak (relevance mode only): add a small bonus for newer screenshots,
        // scaled to each tier's own score spread so it only separates hits of comparable
        // relevance. It can nudge the newest of several similar matches upward; it cannot lift a
        // weak match over a clearly stronger one. Applied per tier so exact vs related is untouched.
        if sort == .relevance {
            applyRecencyTiebreak(to: &hits, tier: .exact)
            applyRecencyTiebreak(to: &hits, tier: .related)
        }

        // File sizes are read from disk once, up front, only when the sort needs them, so the
        // comparator does no I/O and does not stat a file more than once.
        let sizes: [Int64: Int64] = sort.needsFileSize
            ? Dictionary(uniqueKeysWithValues: hits.map { ($0.id, fileSize(of: $0.screenshot.path)) })
            : [:]

        hits.sort { lhs, rhs in
            // Tier always wins: exact matches come before related, in every sort mode.
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            switch sort {
            case .relevance:
                return lhs.score > rhs.score
            case .newest:
                return lhs.screenshot.capturedAt > rhs.screenshot.capturedAt
            case .dateModified:
                return lhs.screenshot.modifiedAt > rhs.screenshot.modifiedAt
            case .dateAdded:
                return lhs.screenshot.indexedAt > rhs.screenshot.indexedAt
            case .largest:
                return (sizes[lhs.id] ?? 0) > (sizes[rhs.id] ?? 0)
            }
        }
        return Array(hits.prefix(limit))
    }

    /// The on-disk byte size of a file, or 0 if it cannot be read.
    private func fileSize(of path: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? Int64) ?? 0
    }

    /// Add a small recency bonus to the hits in one tier, scaled to that tier's score spread so
    /// it acts as a tiebreaker among comparably-relevant results rather than a ranking override.
    /// Rebuilds each affected hit because `SearchHit.score` is immutable.
    private func applyRecencyTiebreak(to hits: inout [SearchHit], tier: SearchTier) {
        let indices = hits.indices.filter { hits[$0].tier == tier }
        guard indices.count >= 2 else { return }

        let scores = indices.map { hits[$0].score }
        guard let minScore = scores.min(), let maxScore = scores.max() else { return }
        let spread = maxScore - minScore
        guard spread > 0 else { return }

        let maxBonus = spread * recencyTiebreakFraction
        let now = Date()
        for i in indices {
            let age = now.timeIntervalSince(hits[i].screenshot.capturedAt)
            // 1.0 for a brand-new capture, tapering linearly to 0 at the recency window edge.
            let freshness = max(0, 1 - age / recencyWindow)
            let bonus = maxBonus * freshness
            guard bonus > 0 else { continue }
            let h = hits[i]
            hits[i] = SearchHit(
                screenshot: h.screenshot,
                score: h.score + bonus,
                matchedKeyword: h.matchedKeyword,
                matchedSemantic: h.matchedSemantic,
                tier: h.tier
            )
        }
    }

    /// Whether the whole query is wrapped in double quotes, i.e. the user asked for a verbatim
    /// phrase. Requires at least one character between the quotes so a lone `"` or `""` is not
    /// treated as a phrase.
    static func isQuotedPhrase(_ s: String) -> Bool {
        s.count >= 3 && s.hasPrefix("\"") && s.hasSuffix("\"")
    }

    /// Remove the surrounding double quotes from a quoted phrase, leaving the inner terms.
    static func stripQuotes(_ s: String) -> String {
        guard isQuotedPhrase(s) else { return s }
        return String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
    }

    /// Whether a query is complete enough to embed for semantic search. A lone short token is
    /// almost always a word still being typed, and embedding it retrieves noise; multi-word
    /// queries and longer single words are treated as intentional and do run semantic.
    private func shouldRunSemantic(for trimmed: String) -> Bool {
        let words = trimmed
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if words.count >= 2 { return true }
        // Single word: only embed once it is long enough to plausibly be a whole word.
        return (words.first?.count ?? 0) >= 5
    }

    /// Decide whether a ranked list of semantic matches carries real signal or is just the flat
    /// noise this embedder produces for meaningless queries. A genuine match has a clear peak:
    /// the top score stands well above the middle of the pack. A noise distribution is flat, so
    /// the top score barely exceeds the median. Requiring a minimum spread rejects the flat case.
    private func hasRealSemanticSignal(_ matches: [(id: Int64, score: Double)]) -> Bool {
        guard let top = matches.first?.score else { return false }
        // A single strong match is meaningful on its own.
        guard matches.count >= 3 else { return top >= relatedFloor }
        let median = matches[matches.count / 2].score
        // Signal requires the best match to lead the median by a clear margin. Flat "near
        // everything" distributions (the trumpet/soccer case) fail this and are dropped whole.
        return (top - median) >= 0.08
    }
}
