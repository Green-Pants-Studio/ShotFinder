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

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "bmp"]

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
        let files = imageFiles(in: folder)
        let total = files.count

        var processed = 0
        var skipped = 0

        for url in files {
            let path = url.path
            let modified = modifiedTime(of: url)

            // Resume ledger: skip unchanged files we already have.
            if let known = fingerprints[path], abs(known - modified) < 1.0 {
                skipped += 1
                continue
            }

            // One image at a time. autoreleasepool guarantees flat memory.
            autoreleasepool {
                guard let analyzed = ImageAnalyzer.analyze(url: url) else {
                    // Not a readable image (e.g. a .mov that slipped through). Skip quietly.
                    return
                }
                let embedding = embedder.vector(for: analyzed.ocrText)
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

    // MARK: - File enumeration

    private func imageFiles(in folder: URL) -> [URL] {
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
            let ext = url.pathExtension.lowercased()
            if Self.imageExtensions.contains(ext) {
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
