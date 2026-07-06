import Foundation

/// Walks a folder of screenshots and builds the index, one image at a time.
///
/// Design rules that keep it from crashing on large libraries:
///   - Enumerate lazily, never load a list of all image data into memory.
///   - Analyze exactly one image at a time inside an autorelease pool.
///   - Write each result to SQLite immediately (durable), so a crash or quit resumes.
///   - Skip files already indexed with an unchanged modified time.
public final class Indexer {

    public struct Progress: Sendable {
        public let processed: Int
        public let skipped: Int
        public let total: Int
        public let currentFilename: String
    }

    private let store: IndexStore
    private let embedder: Embedder

    public init(store: IndexStore, embedder: Embedder) {
        self.store = store
        self.embedder = embedder
    }

    /// Index every image in `folder`. Calls `onProgress` periodically on the calling thread.
    /// Returns (processed, skipped).
    @discardableResult
    public func index(
        folder: URL,
        onProgress: ((Progress) -> Void)? = nil
    ) throws -> (processed: Int, skipped: Int) {

        let fingerprints = try store.indexedFingerprints()
        let files = indexableFiles(in: folder)
        let total = files.count

        // After the index gains image recognition, existing rows have no labels but their files are
        // unchanged, so the resume ledger would skip them forever. On this one pass we bypass the
        // ledger and reprocess every file to add labels. The store clears the flag once every
        // source has been reindexed (see `finish`).
        let bypassLedger = store.needsLabelBackfill

        var processed = 0
        var skipped = 0

        for url in files {
            let path = url.path
            let modified = modifiedTime(of: url)

            // Resume ledger: skip unchanged files we already have (unless a backfill is in progress).
            if !bypassLedger, let known = fingerprints[path], abs(known - modified) < 1.0 {
                skipped += 1
                continue
            }

            // One file at a time. autoreleasepool guarantees flat memory.
            autoreleasepool {
                guard let analyzed = AnalyzerRegistry.analyze(url: url) else {
                    // Not a readable file of any indexable type. Skip quietly.
                    return
                }
                // Embed the OCR text together with the recognized image labels, so semantic
                // search reaches a photo by what it depicts even when it carries no text. For a
                // text-heavy screenshot the labels are a small addition; for a wordless photo they
                // are the only thing the embedding has to work with.
                let embedding = embedder.vector(for: embeddingText(for: analyzed))
                do {
                    try store.upsert(
                        path: path,
                        filename: url.lastPathComponent,
                        source: folder.path,
                        capturedAt: capturedTime(of: url),
                        modifiedAt: Date(timeIntervalSince1970: modified),
                        analyzed: analyzed,
                        embedding: embedding
                    )
                    processed += 1
                } catch {
                    // A single bad row should never abort the whole run.
                    FileHandle.standardError.write(Data("  ! failed to index \(url.lastPathComponent): \(error)\n".utf8))
                }
            }

            if let onProgress, (processed + skipped) % 25 == 0 {
                onProgress(Progress(processed: processed, skipped: skipped, total: total, currentFilename: url.lastPathComponent))
            }
        }

        onProgress?(Progress(processed: processed, skipped: skipped, total: total, currentFilename: ""))
        return (processed, skipped)
    }

    /// The text fed to the embedder: OCR text plus recognized image labels. Labels are appended
    /// after the text so a text-rich item is dominated by its words, while a wordless photo still
    /// gets a meaningful vector from its labels alone.
    private func embeddingText(for analyzed: AnalyzedImage) -> String {
        guard !analyzed.imageLabels.isEmpty else { return analyzed.ocrText }
        let labels = analyzed.imageLabels.joined(separator: ", ")
        let ocr = analyzed.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        return ocr.isEmpty ? labels : ocr + "\n" + labels
    }

    // MARK: - File enumeration

    private func indexableFiles(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .creationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var result: [URL] = []
        for case let url as URL in enumerator {
            if AnalyzerRegistry.canIndex(url) {
                result.append(url)
            }
        }
        return result
    }

    private func modifiedTime(of url: URL) -> Double {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    private func capturedTime(of url: URL) -> Date {
        // Filenames carry the true date far more reliably than filesystem metadata,
        // which a bulk import or move silently resets. Prefer the filename date.
        let values = try? url.resourceValues(forKeys: [.creationDateKey])
        let fsDate = values?.creationDate ?? Date(timeIntervalSince1970: modifiedTime(of: url))
        return DateExtractor.bestDate(filename: url.lastPathComponent, filesystemDate: fsDate)
    }
}
