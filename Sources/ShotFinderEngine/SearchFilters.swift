import Foundation

/// Optional constraints layered on top of a search. Every field is nil/any by default,
/// so an empty `SearchFilters` matches everything and changes nothing.
///
/// Filters use only data already captured at index time (capture date, light/dark signal,
/// dominant palette), so applying them never requires re-indexing.
public struct SearchFilters: Sendable, Equatable {

    public enum UIMode: String, Sendable, CaseIterable {
        case any, light, dark
    }

    /// Inclusive lower bound on `capturedAt`, or nil for no lower bound.
    public var capturedAfter: Date?
    /// Inclusive upper bound on `capturedAt`, or nil for no upper bound.
    public var capturedBefore: Date?
    /// Restrict to light-UI or dark-UI screenshots.
    public var uiMode: UIMode
    /// A named color bucket a screenshot's palette must be near, or nil for any color.
    public var color: ColorBucket?
    /// A user-chosen source folder path to restrict to, or nil for all enabled sources.
    public var source: String?
    /// Restrict to a broad file kind (images / PDFs / documents), for when the user remembers
    /// the format. Nil means any kind.
    public var fileKind: FileKind?
    /// A recognized image content label a screenshot must carry, e.g. "food" or "dog". Nil means
    /// any content. Unlike the fixed color/kind buckets this is open-vocabulary; the UI populates
    /// its choices from the labels actually present in the index.
    public var imageLabel: String?

    /// The set of source paths currently enabled. Applied always (disabled sources must never
    /// appear), so it is NOT a user "filter" and does not count toward `isEmpty`. Nil means "no
    /// restriction" (used by the CLI and tests, which have no enable/disable concept).
    public var allowedSources: Set<String>?

    public init(
        capturedAfter: Date? = nil,
        capturedBefore: Date? = nil,
        uiMode: UIMode = .any,
        color: ColorBucket? = nil,
        source: String? = nil,
        fileKind: FileKind? = nil,
        imageLabel: String? = nil,
        allowedSources: Set<String>? = nil
    ) {
        self.capturedAfter = capturedAfter
        self.capturedBefore = capturedBefore
        self.uiMode = uiMode
        self.color = color
        self.source = source
        self.fileKind = fileKind
        self.imageLabel = imageLabel
        self.allowedSources = allowedSources
    }

    /// True when no USER constraint is set, i.e. this filter would keep every visible row.
    /// `allowedSources` is deliberately excluded: it is a visibility rule, not a user filter, so
    /// an all-enabled library with no chosen filters still counts as empty (browse mode).
    public var isEmpty: Bool {
        capturedAfter == nil && capturedBefore == nil && uiMode == .any
            && color == nil && source == nil && fileKind == nil && imageLabel == nil
    }

    /// Does one screenshot satisfy every active constraint?
    public func matches(_ shot: Screenshot) -> Bool {
        if let allowed = allowedSources, !allowed.contains(shot.source) { return false }
        if let source = source, shot.source != source { return false }
        if let fileKind = fileKind, FileKind(extension: (shot.path as NSString).pathExtension.lowercased()) != fileKind { return false }
        if let after = capturedAfter, shot.capturedAt < after { return false }
        if let before = capturedBefore, shot.capturedAt > before { return false }
        if uiMode != .any {
            let signal = uiMode == .dark ? "dark-ui" : "light-ui"
            if !shot.signals.contains(signal) { return false }
        }
        if let color = color, !color.matches(palette: shot.palette) { return false }
        if let imageLabel = imageLabel, !shot.imageLabels.contains(imageLabel) { return false }
        return true
    }
}

/// A small set of human-named colors the palette can be filtered against. Each screenshot's
/// palette is a list of hex strings; a bucket matches if any palette color is close to it
/// in RGB space.
public enum ColorBucket: String, Sendable, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, pink, gray

    public var id: String { rawValue }

    public var label: String { rawValue.capitalized }

    /// Representative RGB anchor for the bucket, 0...255 per channel.
    public var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .red:    return (220, 40, 40)
        case .orange: return (240, 140, 30)
        case .yellow: return (240, 210, 40)
        case .green:  return (50, 180, 70)
        case .blue:   return (45, 110, 230)
        case .purple: return (150, 70, 220)
        case .pink:   return (235, 90, 170)
        case .gray:   return (128, 128, 128)
        }
    }

    /// How close (Euclidean RGB distance) a palette color must be to count as this bucket.
    /// The palette is 5-bit-quantized at index time, so a generous radius is appropriate.
    private static let matchRadius: Double = 90

    /// True if any hex color in the palette is within `matchRadius` of this bucket's anchor.
    public func matches(palette: [String]) -> Bool {
        let anchor = rgb
        for hex in palette {
            guard let (r, g, b) = ColorBucket.parseHex(hex) else { continue }
            // Gray is special: it is the low-saturation region, not a hue near an anchor.
            if self == .gray {
                let maxC = max(r, g, b), minC = min(r, g, b)
                if maxC - minC <= 28 { return true }
                continue
            }
            let dr = r - anchor.r, dg = g - anchor.g, db = b - anchor.b
            if (dr * dr + dg * dg + db * db).squareRoot() <= ColorBucket.matchRadius {
                return true
            }
        }
        return false
    }

    /// Parse "#RRGGBB" into 0...255 doubles. Returns nil for malformed strings.
    static func parseHex(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF)
        let g = Double((value >> 8) & 0xFF)
        let b = Double(value & 0xFF)
        return (r, g, b)
    }
}
