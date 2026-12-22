import SwiftUI
import ShotFinderEngine

/// The row of filter controls under the search field: date range, light/dark UI, and color.
/// Editing any control mutates `model.filters`, which re-runs the search automatically.
struct FilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            datePicker
            uiModePicker
            colorPicker
            fileKindPicker
            if !model.topLabels.isEmpty {
                contentPicker
            }
            if model.sources.sources.filter({ $0.isEnabled }).count > 1 {
                sourcePicker
            }
            Spacer()
            exactToggle
            if !model.filters.isEmpty {
                Button("Clear") { model.filters = SearchFilters() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Date range

    /// Named relative ranges. Each resolves to a `capturedAfter` bound at selection time.
    private enum DateRange: String, CaseIterable, Identifiable {
        case any = "Any time"
        case today = "Today"
        case week = "Past 7 days"
        case month = "Past 30 days"
        case year = "Past year"

        var id: String { rawValue }

        /// Seconds of look-back from now, or nil for "any time".
        var lookback: TimeInterval? {
            switch self {
            case .any:   return nil
            case .today: return 60 * 60 * 24
            case .week:  return 60 * 60 * 24 * 7
            case .month: return 60 * 60 * 24 * 30
            case .year:  return 60 * 60 * 24 * 365
            }
        }
    }

    private var datePicker: some View {
        Menu {
            ForEach(DateRange.allCases) { range in
                Button {
                    model.filters.capturedAfter = range.lookback.map { Date(timeIntervalSinceNow: -$0) }
                    model.filters.capturedBefore = nil
                } label: {
                    Label(range.rawValue, systemImage: isSelected(range) ? "checkmark" : "")
                }
            }
        } label: {
            filterChip(icon: "calendar", text: selectedRangeLabel, active: model.filters.capturedAfter != nil)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func isSelected(_ range: DateRange) -> Bool {
        guard let lookback = range.lookback else { return model.filters.capturedAfter == nil }
        guard let after = model.filters.capturedAfter else { return false }
        // Match within a minute of the expected bound to account for time elapsed since click.
        return abs(after.timeIntervalSinceNow - (-lookback)) < 60
    }

    private var selectedRangeLabel: String {
        DateRange.allCases.first(where: isSelected)?.rawValue ?? "Any time"
    }

    // MARK: - Light / Dark

    private var uiModePicker: some View {
        Picker("", selection: uiModeBinding) {
            Text("Any").tag(SearchFilters.UIMode.any)
            Image(systemName: "sun.max").tag(SearchFilters.UIMode.light)
            Image(systemName: "moon").tag(SearchFilters.UIMode.dark)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Filter by light or dark screenshots")
    }

    private var uiModeBinding: Binding<SearchFilters.UIMode> {
        Binding(get: { model.filters.uiMode }, set: { model.filters.uiMode = $0 })
    }

    // MARK: - Color

    private var colorPicker: some View {
        Menu {
            Button {
                model.filters.color = nil
            } label: {
                Label("Any color", systemImage: model.filters.color == nil ? "checkmark" : "")
            }
            Divider()
            ForEach(ColorBucket.allCases) { bucket in
                Button {
                    model.filters.color = bucket
                } label: {
                    Label(bucket.label, systemImage: model.filters.color == bucket ? "checkmark" : "")
                }
            }
        } label: {
            filterChip(
                icon: model.filters.color == nil ? "paintpalette" : "circle.fill",
                iconColor: model.filters.color.map { swatch($0) },
                text: model.filters.color?.label ?? "Color",
                active: model.filters.color != nil
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: - File kind

    private var fileKindPicker: some View {
        Menu {
            Button {
                model.filters.fileKind = nil
            } label: {
                Label("Any type", systemImage: model.filters.fileKind == nil ? "checkmark" : "")
            }
            Divider()
            ForEach([FileKind.image, .pdf, .document], id: \.self) { kind in
                Button {
                    model.filters.fileKind = kind
                } label: {
                    Label(kind.label, systemImage: model.filters.fileKind == kind ? "checkmark" : "")
                }
            }
        } label: {
            filterChip(
                icon: "doc",
                text: model.filters.fileKind?.label ?? "Type",
                active: model.filters.fileKind != nil
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: - Content (recognized image labels)

    /// A menu of the recognized image labels actually present in the library, so the user can
    /// narrow to "food" or "dog" photos in one click. The choices come from the index (top labels
    /// by frequency), not a fixed list, because recognition is open-vocabulary.
    private var contentPicker: some View {
        Menu {
            Button {
                model.filters.imageLabel = nil
            } label: {
                Label("Any content", systemImage: model.filters.imageLabel == nil ? "checkmark" : "")
            }
            Divider()
            ForEach(model.topLabels) { entry in
                Button {
                    model.filters.imageLabel = entry.label
                } label: {
                    Label(
                        "\(entry.label)  (\(entry.count))",
                        systemImage: model.filters.imageLabel == entry.label ? "checkmark" : ""
                    )
                }
            }
        } label: {
            filterChip(
                icon: "sparkle.magnifyingglass",
                text: model.filters.imageLabel ?? "Content",
                active: model.filters.imageLabel != nil
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: - Exact (precision mode)

    /// Precision toggle. On means results must literally contain the query (no semantic "related"
    /// matches, no partial-word completion). Sits by the Clear button, on the trailing side, since
    /// it modifies the search rather than filtering its results.
    private var exactToggle: some View {
        Button {
            model.exactSearch.toggle()
        } label: {
            filterChip(icon: "text.magnifyingglass", text: "Exact", active: model.exactSearch)
        }
        .buttonStyle(.plain)
        .help("Match the query text exactly. No similar or semantically related results.")
    }

    // MARK: - Source

    private var sourcePicker: some View {
        Menu {
            Button {
                model.filters.source = nil
            } label: {
                Label("All sources", systemImage: model.filters.source == nil ? "checkmark" : "")
            }
            Divider()
            ForEach(model.sources.sources.filter { $0.isEnabled }) { source in
                Button {
                    model.filters.source = source.url.path
                } label: {
                    Label(source.displayName, systemImage: model.filters.source == source.url.path ? "checkmark" : "")
                }
            }
        } label: {
            filterChip(
                icon: "folder",
                text: sourceLabel,
                active: model.filters.source != nil
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var sourceLabel: String {
        guard let path = model.filters.source else { return "Source" }
        return model.sources.sources.first { $0.url.path == path }?.displayName ?? "Source"
    }

    // MARK: - Shared chip

    private func filterChip(icon: String, iconColor: Color? = nil, text: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundStyle(iconColor ?? (active ? Color.accentColor : .secondary))
            Text(text)
                .font(.system(size: 11))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(active ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        .clipShape(Capsule())
    }
}

/// The SwiftUI color for a bucket, from its RGB anchor.
func swatch(_ bucket: ColorBucket) -> Color {
    let (r, g, b) = bucket.rgb
    return Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255)
}
