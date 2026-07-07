import SwiftUI
import ShotFinderEngine

struct ResultsGrid: View {
    @EnvironmentObject var model: AppModel

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 14)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                if !model.exactHits.isEmpty {
                    section(title: "Exact matches", count: model.exactHits.count, hits: model.exactHits)
                }
                if !model.relatedHits.isEmpty {
                    section(title: "Related", count: model.relatedHits.count, hits: model.relatedHits)
                }
            }
            .padding(16)
        }
    }

    private func section(title: String, count: Int, hits: [SearchHit]) -> some View {
        Section {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(hits) { hit in
                    ResultCard(hit: hit)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
                Spacer()
            }
            .padding(.vertical, 4)
            .background(.regularMaterial)
        }
    }
}

struct ResultCard: View {
    let hit: SearchHit
    @EnvironmentObject var model: AppModel
    @ObservedObject private var thumbnails = ThumbnailLoader.shared
    @State private var hovering = false

    private var thumbnail: NSImage? {
        thumbnails.thumbnail(for: hit.screenshot.path)
    }

    private var isSelected: Bool { model.isSelected(hit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            thumbnailView
            metadata
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(borderColor, lineWidth: isSelected ? 2.5 : 1)
        )
        .shadow(color: .black.opacity(hovering ? 0.12 : 0.04), radius: hovering ? 6 : 2, y: 1)
        .onHover { hovering = $0 }
        // A transparent AppKit overlay owns click/drag: plain click selects (Cmd/Shift-click
        // adds to a multi-selection), double-click opens, and a drag motion starts a real
        // multi-file drag session that exports the full-resolution originals to Finder/Slack/etc.
        .overlay(
            MultiFileDragHandle(
                urlsProvider: { model.dragURLs(startingFrom: hit) },
                onClick: { additive in model.handleClick(hit, additive: additive) },
                onDoubleClick: { model.open(hit) }
            )
        )
        // The preview button sits ABOVE the drag handle so its clicks are not swallowed by the
        // handle. Appears on hover, top-right of the thumbnail area.
        .overlay(alignment: .topTrailing) {
            if hovering {
                previewButton
                    .padding(6)
                    .offset(y: 26) // below the match badge
            }
        }
        .contextMenu {
            Button("Preview") { model.preview(hit) }
            Button("Open") { model.open(hit) }
            Button("Reveal in Finder") { model.reveal(hit) }
        }
        .help("Click to select \u{00B7} Space to preview \u{00B7} Double-click to open")
    }

    /// A quick-look button on hover, so preview is discoverable without knowing the spacebar
    /// shortcut. Placed above the drag overlay so its taps register.
    private var previewButton: some View {
        Button {
            model.preview(hit)
        } label: {
            Image(systemName: "eye.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(6)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .help("Preview (or press space)")
    }

    private var borderColor: Color {
        if isSelected { return Color.accentColor }
        return hovering ? Color.accentColor.opacity(0.6) : Color.black.opacity(0.08)
    }

    /// An SF Symbol to stand in for files that cannot render a thumbnail (text, docs). Images and
    /// PDFs return nil because they render a real thumbnail.
    private var placeholderIcon: String? {
        let ext = (hit.screenshot.path as NSString).pathExtension.lowercased()
        switch FileKind(extension: ext) {
        case .document: return "doc.text"
        case .other: return "doc"
        case .image, .pdf: return nil
        }
    }

    /// A shot is "portrait" when notably taller than wide, i.e. a phone screenshot. Those are
    /// shown fit (whole image, letterboxed) rather than fill, so they are not ugly-cropped.
    private var isPortrait: Bool {
        let w = hit.screenshot.width, h = hit.screenshot.height
        return w > 0 && h > 0 && Double(h) / Double(w) > 1.3
    }

    private var thumbnailView: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .windowBackgroundColor))
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: isPortrait ? .fit : .fill)
            } else if let icon = placeholderIcon {
                // Text and document files have no renderable page image; show a kind icon
                // instead of an endless spinner.
                Image(systemName: icon)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        // Pin the width to the card so a fitted portrait (phone) thumbnail can never report an
        // intrinsic size that widens the grid cell and makes the whole grid scroll sideways.
        .frame(maxWidth: .infinity)
        .frame(height: 140)
        .clipped()
        .overlay(alignment: .topTrailing) {
            matchBadge.padding(6)
        }
        .overlay(alignment: .topLeading) {
            kindBadge.padding(6)
        }
    }

    /// Why this result matched: MATCH = the search words appear in the screenshot's text;
    /// RELATED = it is semantically similar. Deliberately not "TEXT" (which read as a text
    /// message or a text-file type) now that a separate Type filter exists.
    private var matchBadge: some View {
        HStack(spacing: 3) {
            if hit.matchedKeyword {
                Label("MATCH", systemImage: "magnifyingglass").matchBadgeStyle(.blue)
            } else if hit.matchedSemantic {
                Label("RELATED", systemImage: "sparkles").matchBadgeStyle(.purple)
            }
        }
    }

    /// A small kind badge for non-image results (e.g. PDF), so a document result reads as a
    /// document at a glance. Images get no badge to avoid clutter on the common case.
    @ViewBuilder
    private var kindBadge: some View {
        let ext = (hit.screenshot.path as NSString).pathExtension.lowercased()
        if ext == "pdf" {
            Text("PDF").badgeStyle(.red)
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The smart snippet is the title now: it says what the screenshot IS, which the
            // filename never did. Two lines so a route or heading is not cut off mid-phrase.
            // For a wordless image, the recognized labels take that role instead.
            Text(titleText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hasTitleContent ? .primary : .secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                paletteSwatches
                Text(attributeLine)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if model.showsSourceTags {
                Text(model.sourceName(for: hit.screenshot.source))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A tidy row of the dominant colors captured for this screenshot.
    @ViewBuilder
    private var paletteSwatches: some View {
        let colors = hit.screenshot.palette.prefix(4)
        if !colors.isEmpty {
            HStack(spacing: 2) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, hex in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(hex: hex) ?? .clear)
                        .frame(width: 10, height: 10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.black.opacity(0.12), lineWidth: 0.5)
                        )
                }
            }
        }
    }

    /// Date plus the signals a viewer cares about, e.g. "Mar 14, 2024 \u{00B7} Dark UI \u{00B7} 2560x1440".
    private var attributeLine: String {
        var parts: [String] = [dateText]
        if hit.screenshot.signals.contains("dark-ui") {
            parts.append("Dark UI")
        } else if hit.screenshot.signals.contains("light-ui") {
            parts.append("Light UI")
        }
        if hit.screenshot.width > 0, hit.screenshot.height > 0 {
            parts.append("\(hit.screenshot.width)\u{00D7}\(hit.screenshot.height)")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var dateText: String {
        hit.screenshot.capturedAt.formatted(.dateTime.year().month(.abbreviated).day())
    }

    /// The smart one-liner: the most informative line of OCR, biased toward the query.
    private var snippet: String {
        SnippetExtractor.snippet(from: hit.screenshot.ocrText, query: model.query)
    }

    /// The title line. Prefer the OCR snippet; for a wordless image, fall back to what it depicts
    /// (recognized labels) so a photo reads as "beach, ocean, sky" instead of "No readable text".
    private var titleText: String {
        if !snippet.isEmpty { return snippet }
        let labels = hit.screenshot.imageLabels
        return labels.isEmpty ? "No readable text" : labels.prefix(5).joined(separator: ", ")
    }

    /// Whether the title is real content (text or labels) rather than the empty fallback.
    private var hasTitleContent: Bool {
        !snippet.isEmpty || !hit.screenshot.imageLabels.isEmpty
    }
}

extension Color {
    /// Build a Color from a "#RRGGBB" hex string, or nil if it cannot be parsed.
    init?(hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        self = Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

extension View {
    func badgeStyle(_ color: Color) -> some View {
        self
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.9))
            .clipShape(Capsule())
    }

    /// Match-reason badge: a small icon plus a short word, tight enough for a card corner.
    func matchBadgeStyle(_ color: Color) -> some View {
        self
            .labelStyle(.titleAndIcon)
            .font(.system(size: 8, weight: .bold))
            .imageScale(.small)
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.9))
            .clipShape(Capsule())
    }
}
