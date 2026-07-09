import Foundation

/// Extracts text from Office/iWork document containers. A .docx (and the older XML .pages) is a
/// zip archive with the text held in an XML part; we read that part and strip the tags.
///
/// This is the fiddliest analyzer: the formats are containers, not plain files. It handles .docx
/// robustly. Modern .pages uses a proprietary binary (IWA) format that is not feasible to parse
/// here, so .pages is best-effort: the older XML variant works, newer ones fail gracefully (the
/// file is simply skipped, never crashing the index run).
public enum DocumentAnalyzer: FileAnalyzer {

    public static let handledExtensions: Set<String> = ["docx", "pages"]

    private static let maxCharacters = 40_000

    public static func analyze(url: URL) -> AnalyzedImage? {
        let ext = url.pathExtension.lowercased()
        let xml: String?
        switch ext {
        case "docx":
            xml = entry(in: url, named: "word/document.xml")
        case "pages":
            // Older Pages stored index.xml; newer stores a binary bundle we cannot read.
            xml = entry(in: url, named: "index.xml")
        default:
            xml = nil
        }

        guard let xml, let text = plainText(fromXML: xml) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return AnalyzedImage(
            ocrText: String(trimmed.prefix(maxCharacters)),
            width: 0,
            height: 0,
            palette: [],
            signals: ["document"]
        )
    }

    /// The most decompressed bytes we read from one zip entry. A malicious .docx can be a zip bomb
    /// (a tiny file that inflates to gigabytes); reading the entry unbounded would exhaust memory.
    /// The findable identity of a document is in its first stretch, so a bounded read is enough.
    private static let maxEntryBytes = 4_000_000

    /// Read a single entry out of a zip container by shelling out to the system `unzip`. Piping
    /// to stdout (`-p`) avoids writing temp files. Reads at most `maxEntryBytes` and then kills
    /// the process, so a decompression bomb cannot fill memory. Returns nil if the entry is absent
    /// or unzip fails (e.g. a modern binary .pages bundle).
    private static func entry(in url: URL, named entry: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, entry]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        // Read up to the cap in chunks; stop and terminate unzip once we have enough or hit EOF.
        var data = Data()
        let reader = pipe.fileHandleForReading
        while data.count < maxEntryBytes {
            let chunk = reader.readData(ofLength: 65_536)
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        if process.isRunning { process.terminate() }
        // Drain any remaining piped output so terminate() does not deadlock on a full pipe buffer.
        _ = try? reader.readToEnd()
        process.waitUntilExit()

        guard !data.isEmpty else { return nil }
        return String(data: data.prefix(maxEntryBytes), encoding: .utf8)
    }

    /// Turn document XML into readable text: keep paragraph/line breaks, drop every tag, and
    /// decode the handful of XML entities that appear in body text.
    private static func plainText(fromXML xml: String) -> String? {
        var s = xml
        // Preserve structure: paragraph and line-break tags become newlines before tag stripping.
        for br in ["</w:p>", "<w:br/>", "<w:br />", "</p>", "<br/>", "<br />"] {
            s = s.replacingOccurrences(of: br, with: "\n")
        }
        // Strip all remaining tags.
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        // Decode common entities.
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        // Collapse runs of blank lines.
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return s
    }
}
