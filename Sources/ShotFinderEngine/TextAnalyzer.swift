import Foundation

/// Reads plain-text formats directly: .txt, .md, .csv, and .rtf. No OCR, no rendering, just the
/// file's text, capped so an enormous log or export does not dominate the index or the embedding.
///
/// These slot into the analyzer registry exactly like images and PDFs, so a note or a saved
/// CSV export becomes findable by the same search as everything else.
public enum TextAnalyzer: FileAnalyzer {

    public static let handledExtensions: Set<String> = ["txt", "md", "markdown", "csv", "rtf", "log", "tsv"]

    /// Cap the extracted text. The searchable identity of a text file is in its first stretch;
    /// beyond this the embedding gets diluted and the index bloats for little recall gain.
    private static let maxCharacters = 20_000

    /// Never read more than this many bytes from disk. A junk-drawer folder can hold a multi-GB
    /// log or export; reading the whole file just to keep the first 20k chars would exhaust
    /// memory. We read a bounded prefix (generous multiple of maxCharacters to cover multi-byte
    /// encodings) and analyze that.
    private static let maxBytes = 1_000_000

    public static func analyze(url: URL) -> AnalyzedImage? {
        guard let raw = readText(url) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let text = String(trimmed.prefix(maxCharacters))
        return AnalyzedImage(
            ocrText: text,
            width: 0,
            height: 0,
            palette: [],
            signals: ["text"]
        )
    }

    /// Read up to `maxBytes` of the file as text. RTF is unwrapped to its plain string; everything
    /// else is decoded as UTF-8 with a lenient fallback so an odd encoding does not lose the file.
    private static func readText(_ url: URL) -> String? {
        guard let data = boundedData(url) else { return nil }

        if url.pathExtension.lowercased() == "rtf" {
            return (try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ))?.string
        }

        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        // Fall back to a forgiving encoding for non-UTF-8 text files.
        return String(data: data, encoding: .isoLatin1)
    }

    /// Read at most `maxBytes` from the file without pulling the whole thing into memory.
    private static func boundedData(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }
}
