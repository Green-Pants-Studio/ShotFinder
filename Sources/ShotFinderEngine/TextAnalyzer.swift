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

    /// Read the file as text. RTF is unwrapped to its plain string; everything else is decoded
    /// as UTF-8 with a lenient fallback so an odd encoding does not lose the whole file.
    private static func readText(_ url: URL) -> String? {
        if url.pathExtension.lowercased() == "rtf" {
            guard let data = try? Data(contentsOf: url),
                  let attributed = try? NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil
                  )
            else { return nil }
            return attributed.string
        }

        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            return utf8
        }
        // Fall back to a forgiving encoding for non-UTF-8 text files.
        return try? String(contentsOf: url, encoding: .isoLatin1)
    }
}
