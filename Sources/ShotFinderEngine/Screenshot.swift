import Foundation

/// One indexed screenshot and everything the engine knows about it.
public struct Screenshot: Sendable, Identifiable {
    public let id: Int64
    public let path: String
    public let filename: String
    /// The source folder this item was indexed from. Its provenance, shown as a tag and usable
    /// as a search filter.
    public let source: String
    public let capturedAt: Date
    public let indexedAt: Date
    /// Filesystem last-modified time, for the "date modified" sort.
    public let modifiedAt: Date
    public let width: Int
    public let height: Int
    public let ocrText: String
    /// Dominant colors as hex strings, most prominent first.
    public let palette: [String]
    /// Coarse UI signals detected from the image, e.g. "light-ui", "dark-ui".
    public let signals: [String]
    /// Recognized image content labels (scene/object), e.g. "beach", "dog", "food". Empty for
    /// non-image formats and for images where nothing cleared the confidence bar. These let a
    /// query like "beach" find a photo that has no on-screen text at all.
    public let imageLabels: [String]

    public init(
        id: Int64,
        path: String,
        filename: String,
        source: String,
        capturedAt: Date,
        indexedAt: Date,
        modifiedAt: Date = Date(timeIntervalSince1970: 0),
        width: Int,
        height: Int,
        ocrText: String,
        palette: [String],
        signals: [String],
        imageLabels: [String] = []
    ) {
        self.id = id
        self.path = path
        self.filename = filename
        self.source = source
        self.capturedAt = capturedAt
        self.indexedAt = indexedAt
        self.modifiedAt = modifiedAt
        self.width = width
        self.height = height
        self.ocrText = ocrText
        self.palette = palette
        self.signals = signals
        self.imageLabels = imageLabels
    }
}

/// The raw output of analyzing a single image file, before it is persisted.
public struct AnalyzedImage: Sendable {
    public let ocrText: String
    public let width: Int
    public let height: Int
    public let palette: [String]
    public let signals: [String]
    /// Recognized scene/object labels for images, most confident first. Empty for formats that
    /// have no visual content to classify (PDF text, plain text, documents).
    public let imageLabels: [String]

    public init(
        ocrText: String,
        width: Int,
        height: Int,
        palette: [String],
        signals: [String],
        imageLabels: [String] = []
    ) {
        self.ocrText = ocrText
        self.width = width
        self.height = height
        self.palette = palette
        self.signals = signals
        self.imageLabels = imageLabels
    }
}

/// One recognized image label and how many indexed rows carry it. A named, identifiable type
/// (rather than a positional tuple) so it flows cleanly through SwiftUI's `@Published` and
/// `ForEach`, which observe and diff `Equatable`/`Identifiable` values reliably but treat bare
/// tuples poorly.
public struct LabelCount: Sendable, Identifiable, Equatable {
    public let label: String
    public let count: Int

    public var id: String { label }

    public init(label: String, count: Int) {
        self.label = label
        self.count = count
    }
}

/// Which relevance tier a hit belongs to. Exact matches (the query text actually appears)
/// always rank above related matches (semantically similar but no shared text).
public enum SearchTier: Int, Sendable, Comparable {
    case exact = 0
    case related = 1

    public static func < (lhs: SearchTier, rhs: SearchTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A search hit, carrying the matched screenshot plus why and how strongly it matched.
public struct SearchHit: Sendable, Identifiable {
    public var id: Int64 { screenshot.id }
    public let screenshot: Screenshot
    /// Combined relevance score, higher is better.
    public let score: Double
    /// Which retrieval paths contributed, for transparency and UI.
    public let matchedKeyword: Bool
    public let matchedSemantic: Bool
    /// The tier this hit belongs to: exact (text present) or related (semantic only).
    public let tier: SearchTier

    public init(
        screenshot: Screenshot,
        score: Double,
        matchedKeyword: Bool,
        matchedSemantic: Bool,
        tier: SearchTier = .exact
    ) {
        self.screenshot = screenshot
        self.score = score
        self.matchedKeyword = matchedKeyword
        self.matchedSemantic = matchedSemantic
        self.tier = tier
    }
}

/// A snapshot of the whole indexed library, for the empty-state welcome view. All derived from
/// data already captured at index time, so producing it needs no re-analysis.
public struct LibraryStats: Sendable {
    public let total: Int
    public let earliest: Date?
    public let latest: Date?
    public let thisWeek: Int
    public let thisMonth: Int
    /// How many screenshots were detected as dark-UI. Light is the remainder.
    public let darkCount: Int

    public init(total: Int, earliest: Date?, latest: Date?, thisWeek: Int, thisMonth: Int, darkCount: Int) {
        self.total = total
        self.earliest = earliest
        self.latest = latest
        self.thisWeek = thisWeek
        self.thisMonth = thisMonth
        self.darkCount = darkCount
    }

    public var lightCount: Int { max(0, total - darkCount) }

    /// Share of the library that is light-UI, 0...1. Zero when the library is empty.
    public var lightFraction: Double {
        total > 0 ? Double(lightCount) / Double(total) : 0
    }
}

/// How the user wants results ordered. In every mode, tiers stay grouped (exact above related);
/// the mode decides the order within each tier.
public enum SortMode: String, Sendable, CaseIterable {
    /// Relevance score within each tier.
    case relevance
    /// Newest capture date first.
    case newest
    /// Most recently modified on disk first.
    case dateModified
    /// Most recently indexed (added to ShotFinder) first.
    case dateAdded
    /// Largest file first.
    case largest

    public var label: String {
        switch self {
        case .relevance: return "Best match"
        case .newest: return "Newest"
        case .dateModified: return "Date modified"
        case .dateAdded: return "Date added"
        case .largest: return "Size"
        }
    }

    /// Whether this mode needs the file size, which the engine reads from disk only when asked.
    public var needsFileSize: Bool { self == .largest }
}
