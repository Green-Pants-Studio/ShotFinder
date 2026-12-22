import SwiftUI
import ShotFinderEngine

/// The empty-state welcome screen. The search field is the hero here: large, centered, and
/// focused on open, so the app reads as a product you search with (Spotlight/Raycast) rather
/// than a database you query. Stats collapse to one quiet line, suggestions sit under the field,
/// and the guidance tip stays light.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    /// Starter searches. Broad, common screenshot content so at least a few will hit most
    /// libraries. Tapping one fills the search field and runs it.
    private let suggestions = ["invoice", "receipt", "meeting", "error", "sign up", "dashboard", "flight"]

    private let accent = Color(.sRGB, red: 0.184, green: 0.435, blue: 0.922) // #2F6FEB

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 30).frame(maxHeight: 90)

            VStack(spacing: 22) {
                appMark
                headline
                suggestionRow
                tip
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 40)

            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backdrop)
    }

    // MARK: - Backdrop

    /// A very soft radial wash behind the hero, so the center has a gentle glow instead of a
    /// flat white void. Subtle enough to stay calm in both light and dark.
    private var backdrop: some View {
        RadialGradient(
            colors: [accent.opacity(0.06), .clear],
            center: .init(x: 0.5, y: 0.34),
            startRadius: 0,
            endRadius: 460
        )
        .ignoresSafeArea()
    }

    // MARK: - Header

    private var appMark: some View {
        RoundedRectangle(cornerRadius: 15, style: .continuous)
            .fill(LinearGradient(colors: [accent, accent.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 54, height: 54)
            .overlay(
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white)
            )
            .shadow(color: accent.opacity(0.30), radius: 12, y: 5)
    }

    private var headline: some View {
        VStack(spacing: 6) {
            Text("Find any screenshot in seconds")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.primary)
            Text("Search the bar above by the words on a screenshot, or by what it means.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    // MARK: - Suggestions

    private var suggestionRow: some View {
        FlowLayout(spacing: 8) {
            ForEach(suggestions, id: \.self) { term in
                SuggestionChip(term: term, accent: accent) {
                    model.query = term
                    model.scheduleSearch()
                }
            }
        }
    }

    // MARK: - Tip + quiet stats

    private var tip: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow.opacity(0.85))
                Text("Search the words that are ")
                    .foregroundStyle(.secondary)
                + Text("on").italic().foregroundStyle(.primary)
                + Text(" the screenshot, like the name printed on a card.")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11))

            if let line = statsLine {
                Text(line)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .padding(.top, 8)
    }

    /// The whole library reduced to one reassuring line: no spreadsheet, just context.
    private var statsLine: String? {
        guard let stats = model.stats, stats.total > 0 else { return nil }
        var parts = ["\(stats.total.formatted()) indexed"]
        if stats.thisWeek > 0 { parts.append("\(stats.thisWeek) new this week") }
        if let earliest = stats.earliest, let latest = stats.latest {
            let f = Date.FormatStyle().month(.abbreviated).year()
            let a = earliest.formatted(f), b = latest.formatted(f)
            parts.append(a == b ? a : "\(a)\u{2009}\u{2013}\u{2009}\(b)")
        }
        return parts.joined(separator: "  \u{00B7}  ")
    }
}

/// A starter-search pill that brightens on hover so it clearly reads as clickable.
private struct SuggestionChip: View {
    let term: String
    let accent: Color
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(term)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? .white : accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(hovering ? accent : accent.opacity(0.10)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
