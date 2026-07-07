import Foundation
import ShotFinderEngine

// ShotFinder CLI: the engine's proving ground.
//   shotfinder index <folder>      Build/update the index.
//   shotfinder search <query>      Keyword + semantic search.
//   shotfinder stats               Show index size.

let defaultDBPath = ("~/Library/Application Support/ShotFinder/index.sqlite" as NSString)
    .expandingTildeInPath

func ensureParentDir(_ path: String) {
    let dir = (path as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
}

func formatDuration(_ seconds: Double) -> String {
    if seconds < 60 { return String(format: "%.1fs", seconds) }
    let m = Int(seconds) / 60, s = Int(seconds) % 60
    return "\(m)m \(s)s"
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
    print("""
    ShotFinder engine CLI

    Usage:
      shotfinder index <folder>     Index a folder of screenshots
      shotfinder search <query>     Search the index
      shotfinder stats              Show index statistics
    """)
    exit(0)
}

do {
    ensureParentDir(defaultDBPath)
    let store = try IndexStore(path: defaultDBPath)
    let embedder = Embedder()

    switch command {
    case "index":
        guard args.count >= 2 else {
            print("Usage: shotfinder index <folder>"); exit(1)
        }
        let folder = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath)
        print("Indexing \(folder.path)")
        print("Embedding model available: \(embedder.isAvailable ? "yes (dim \(embedder.dimension))" : "no")")
        print("Index database: \(defaultDBPath)\n")

        let indexer = Indexer(store: store, embedder: embedder)
        let wasBackfilling = store.needsLabelBackfill
        if wasBackfilling {
            print("Backfilling image recognition on existing rows (one-time full pass)...\n")
        }
        let start = Date()
        let (processed, skipped) = try indexer.index(folder: folder) { p in
            let done = p.processed + p.skipped
            let elapsed = Date().timeIntervalSince(start)
            let rate = elapsed > 0 ? Double(p.processed) / elapsed : 0
            let line = String(
                format: "\r  %d/%d  (%d new, %d skipped)  %.1f img/s  %@   ",
                done, p.total, p.processed, p.skipped, rate,
                String(p.currentFilename.prefix(40))
            )
            FileHandle.standardError.write(Data(line.utf8))
        }
        // The single indexed folder is this invocation's whole library, so a pending backfill is
        // complete once it finishes. Clear the flag to restore the fast resume path next time.
        if wasBackfilling { try store.markLabelBackfillComplete() }
        let elapsed = Date().timeIntervalSince(start)
        let total = try store.count()
        print("\n\nDone in \(formatDuration(elapsed)).")
        print("  Newly indexed: \(processed)")
        print("  Skipped (already current): \(skipped)")
        print("  Total in index: \(total)")

    case "search":
        guard args.count >= 2 else {
            print("Usage: shotfinder search <query>"); exit(1)
        }
        // Optional --newest flag flips the sort; --exact turns on precision mode (literal, no
        // semantic). Everything else is the query text.
        let searchArgs = args.dropFirst()
        let sortNewest = searchArgs.contains("--newest")
        let exact = searchArgs.contains("--exact")
        let query = searchArgs.filter { $0 != "--newest" && $0 != "--exact" }.joined(separator: " ")
        let engine = SearchEngine(store: store, embedder: embedder)
        let start = Date()
        let hits = try engine.search(query, sort: sortNewest ? .newest : .relevance, exact: exact, limit: 20)
        let elapsed = Date().timeIntervalSince(start)

        let exactCount = hits.filter { $0.tier == .exact }.count
        let relatedCount = hits.count - exactCount
        print("Query: \"\(query)\"  (sort: \(sortNewest ? "newest" : "relevance"))")
        print("Found \(hits.count) hits (\(exactCount) exact, \(relatedCount) related) in \(String(format: "%.0fms", elapsed * 1000))\n")

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        var lastTier: SearchTier?
        for (i, hit) in hits.enumerated() {
            if hit.tier != lastTier {
                print(hit.tier == .exact ? "-- Exact matches --" : "\n-- Related (semantic) --")
                lastTier = hit.tier
            }
            let snippet = SnippetExtractor.snippet(from: hit.screenshot.ocrText, query: query)
            print(String(format: "%2d. [%.3f] %@", i + 1, hit.score, hit.screenshot.filename))
            print("     \(df.string(from: hit.screenshot.capturedAt))  \(snippet)")
        }

    case "stats":
        let total = try store.count()
        print("Index: \(defaultDBPath)")
        print("Screenshots indexed: \(total)")
        print("Embedding model: \(embedder.isAvailable ? "available (dim \(embedder.dimension))" : "unavailable")")

    default:
        print("Unknown command: \(command)")
        exit(1)
    }
} catch {
    FileHandle.standardError.write(Data("Error: \(error)\n".utf8))
    exit(1)
}
