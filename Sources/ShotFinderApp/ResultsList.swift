import SwiftUI
import ShotFinderEngine

/// A dense, scannable list view of results: one row per screenshot with a small thumbnail, the
/// date, the smart snippet, and match badges in aligned columns. Built for skimming many hits
/// fast, the complement to the visual grid.
struct ResultsList: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                if !model.exactHits.isEmpty {
                    section(title: "Exact matches", count: model.exactHits.count, hits: model.exactHits)
                }
                if !model.relatedHits.isEmpty {
                    section(title: "Related", count: model.relatedHits.count, hits: model.relatedHits)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func section(title: String, count: Int, hits: [SearchHit]) -> some View {
        Section {
            ForEach(hits) { hit in
                ResultRow(hit: hit)
                Divider().opacity(0.4)
            }
        } header: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
                Spacer()
            }
            .padding(.vertical, 6)
            .background(.regularMaterial)
        }
    }
}

private struct ResultRow: View {
    let hit: SearchHit
    @EnvironmentObject var model: AppModel
    @ObservedObject private var thumbnails = ThumbnailLoader.shared
    @State private var hovering = false

    private var isSelected: Bool { model.isSelected(hit) }

    private var snippet: String {
        SnippetExtractor.snippet(from: hit.screenshot.ocrText, query: model.query)
    }

    /// The title line. Prefer the OCR snippet; for a wordless image, fall back to what it depicts
    /// (recognized labels) so a photo reads as "beach, ocean, sky" instead of "No readable text".
    private var titleText: String {
        if !snippet.isEmpty { return snippet }
        let labels = hit.screenshot.imageLabels
        return labels.isEmpty ? "No readable text" : labels.prefix(4).joined(separator: ", ")
    }

    /// Whether the title is a real content line (text or labels) rather than the empty fallback.
    private var hasTitleContent: Bool {
        !snippet.isEmpty || !hit.screenshot.imageLabels.isEmpty
    }

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hasTitleContent ? .primary : .secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(sortDetail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if hit.screenshot.signals.contains("dark-ui") {
                        tag("Dark")
                    } else if hit.screenshot.signals.contains("light-ui") {
                        tag("Light")
                    }
                    if model.showsSourceTags {
                        tag(model.sourceName(for: hit.screenshot.source))
                    }
                }
            }
            Spacer(minLength: 8)
            matchBadge
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : (hovering ? Color.primary.opacity(0.05) : .clear))
        )
        .contentShape(Rectangle())
        .overlay(
            MultiFileDragHandle(
                urlsProvider: { model.dragURLs(startingFrom: hit) },
                onClick: { additive in model.handleClick(hit, additive: additive) },
                onDoubleClick: { model.open(hit) }
            )
        )
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Preview") { model.preview(hit) }
            Button("Open") { model.open(hit) }
            Button("Reveal in Finder") { model.reveal(hit) }
        }
        .help(hit.screenshot.filename)
    }

    private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .windowBackgroundColor))
            if let image = thumbnails.thumbnail(for: hit.screenshot.path) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: 64, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var dateText: String {
        hit.screenshot.capturedAt.formatted(.dateTime.year().month(.abbreviated).day())
    }

    /// The metadata value that reflects the active sort, so what you sorted by is visible. Size
    /// is read from disk lazily (only the visible rows, only when sorting by size).
    private var sortDetail: String {
        switch model.sortMode {
        case .dateModified:
            return "Modified " + hit.screenshot.modifiedAt.formatted(.dateTime.year().month(.abbreviated).day())
        case .dateAdded:
            return "Added " + hit.screenshot.indexedAt.formatted(.dateTime.year().month(.abbreviated).day())
        case .largest:
            return fileSizeText
        case .relevance, .newest:
            return dateText
        }
    }

    private var fileSizeText: String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: hit.screenshot.path)
        let bytes = (attrs?[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.12))
            .clipShape(Capsule())
    }

    @ViewBuilder
    private var matchBadge: some View {
        HStack(spacing: 3) {
            if hit.matchedKeyword {
                Label("MATCH", systemImage: "magnifyingglass").matchBadgeStyle(.blue)
            } else if hit.matchedSemantic {
                Label("RELATED", systemImage: "sparkles").matchBadgeStyle(.purple)
            }
        }
    }
}
