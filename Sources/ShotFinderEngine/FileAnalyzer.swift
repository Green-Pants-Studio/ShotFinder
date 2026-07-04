import Foundation

/// A pluggable extractor for one family of file types. Each analyzer turns a file into the common
/// `AnalyzedImage` payload (text + dimensions + palette + signals) that the index stores and
/// searches. New formats (PDF, text, docx) are added by writing an analyzer and registering it,
/// with no change to the indexer or store. The name `AnalyzedImage` is historical; it is really
/// "analyzed content" now.
public protocol FileAnalyzer {
    /// Lowercased file extensions this analyzer handles, e.g. ["png", "jpg"] or ["pdf"].
    static var handledExtensions: Set<String> { get }

    /// Extract content from the file, or nil if it cannot be read as this type.
    static func analyze(url: URL) -> AnalyzedImage?
}

/// Dispatches a file to the right analyzer by extension. The single place that knows which
/// formats ShotFinder can index, so callers ask "can you handle this?" without listing types.
public enum AnalyzerRegistry {

    /// Registered analyzers, in priority order. Adding a format is a one-line append here.
    private static let analyzers: [FileAnalyzer.Type] = [
        ImageAnalyzer.self,
        PDFAnalyzer.self,
        TextAnalyzer.self,
        DocumentAnalyzer.self,
    ]

    /// Every extension any registered analyzer can handle. Used to enumerate candidate files.
    public static let indexableExtensions: Set<String> = {
        analyzers.reduce(into: Set<String>()) { $0.formUnion($1.handledExtensions) }
    }()

    /// Whether some analyzer can handle this file's extension.
    public static func canIndex(_ url: URL) -> Bool {
        indexableExtensions.contains(url.pathExtension.lowercased())
    }

    /// Analyze a file with the first analyzer that handles its extension, or nil if none does or
    /// the file cannot be read.
    public static func analyze(url: URL) -> AnalyzedImage? {
        let ext = url.pathExtension.lowercased()
        guard let analyzer = analyzers.first(where: { $0.handledExtensions.contains(ext) }) else {
            return nil
        }
        return analyzer.analyze(url: url)
    }

    /// The broad kind of a file, for the file-type filter and display.
    public static func kind(of url: URL) -> FileKind {
        FileKind(extension: url.pathExtension.lowercased())
    }
}

/// A coarse content category a user might filter by when they DO remember the format.
public enum FileKind: String, Sendable, CaseIterable {
    case image
    case pdf
    case document
    case other

    public init(extension ext: String) {
        switch ext {
        case "png", "jpg", "jpeg", "heic", "tiff", "gif", "bmp": self = .image
        case "pdf": self = .pdf
        case "txt", "md", "markdown", "csv", "tsv", "rtf", "log", "docx", "pages": self = .document
        default: self = .other
        }
    }

    public var label: String {
        switch self {
        case .image: return "Images"
        case .pdf: return "PDFs"
        case .document: return "Documents"
        case .other: return "Other"
        }
    }
}
