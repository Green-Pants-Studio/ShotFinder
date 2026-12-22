import SwiftUI
import ShotFinderEngine

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var searchFocused: Bool
    @State private var showSources = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            // The search field is ALWAYS mounted here, at a single stable position, so it is
            // never destroyed and focus/keystrokes can never be dropped when results appear.
            searchBar
            Divider()

            if model.hasActiveSearch {
                FilterBar()
                Divider()
                content
            } else {
                // Empty state: warm welcome content below the field.
                WelcomeView()
            }

            Divider()
            statusBar
        }
        .frame(minWidth: 720, minHeight: 520)
        .background(WindowFrameSaver(autosaveName: "ShotFinderMainWindow").frame(width: 0, height: 0))
        .onAppear { searchFocused = true }
        .sheet(isPresented: $showSources) {
            SourcesPanel()
                .environment(model)
        }
        // Spacebar previews the selected result (Quick Look), like Finder. Ignored while the
        // search field is focused so it still types a space there, and only acts on a single
        // selection.
        .onKeyPress(.space) {
            guard !searchFocused, model.selectedIDs.count == 1 else { return .ignored }
            model.previewSelection()
            return .handled
        }
    }

    // MARK: - Persistent search field

    /// The one search field. Always present, never swapped. On the empty screen it renders a
    /// touch larger and softer to feel like the app's hero; once searching, it settles into a
    /// compact bar. Only its styling changes, never its identity.
    private var searchBar: some View {
        @Bindable var model = model
        let hero = !model.hasActiveSearch
        return HStack(spacing: 11) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: hero ? 16 : 14, weight: hero ? .medium : .regular))
                .foregroundStyle(searchFocused ? Color.accentColor : .secondary)
            TextField("", text: $model.query, prompt: Text(prompt).foregroundStyle(.secondary))
                .textFieldStyle(.plain)
                .font(.system(size: hero ? 17 : 15))
                .focused($searchFocused)
                .onChange(of: model.query) { _, _ in model.scheduleSearch() }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    model.scheduleSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, hero ? 16 : 12)
        .animation(.easeOut(duration: 0.15), value: hero)
    }

    private var prompt: String {
        if let total = model.stats?.total, total > 0 {
            return "Search \(total.formatted()) screenshots\u{2026}"
        }
        return "Search your screenshots by text or meaning"
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if model.hits.isEmpty && !model.isSearching {
            noResults
        } else {
            VStack(spacing: 0) {
                resultsHeader
                if model.resultLayout == .grid {
                    ResultsGrid()
                } else {
                    ResultsList()
                }
            }
        }
    }

    /// A thin bar above the results with the count and the sort toggle.
    private var resultsHeader: some View {
        @Bindable var model = model
        return HStack {
            Text("\(model.hits.count) results")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if !model.selectedIDs.isEmpty {
                Text("\(model.selectedIDs.count) selected")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .monospacedDigit()
                Button("Deselect") { model.selectedIDs = [] }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            layoutToggle
            sortMenu
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Sort menu offering every order. A menu (not a segmented control) so it stays compact as
    /// the option count grows, and reads the same in grid and list views.
    private var sortMenu: some View {
        Menu {
            ForEach(SortMode.allCases, id: \.self) { mode in
                Button {
                    model.sortMode = mode
                } label: {
                    Label(mode.label, systemImage: model.sortMode == mode ? "checkmark" : "")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 10))
                Text(model.sortMode.label)
                    .font(.system(size: 11))
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Change how results are ordered")
    }

    /// Grid vs list. Icon-only segmented control to keep the header compact.
    private var layoutToggle: some View {
        @Bindable var model = model
        return Picker("", selection: $model.resultLayout) {
            Image(systemName: "square.grid.2x2").tag(AppModel.ResultLayout.grid)
            Image(systemName: "list.bullet").tag(AppModel.ResultLayout.list)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Switch between grid and list view")
    }

    private var noResults: some View {
        VStack(spacing: 8) {
            Spacer()
            Text("No matches for \u{201C}\(model.query)\u{201D}")
                .font(.system(size: 15, weight: .medium))
            Text("Text-heavy content searches best. Purely visual shots may need a different phrase.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Status bar

    private var statusBar: some View {
        HStack(spacing: 12) {
            if model.isIndexing {
                ProgressView().controlSize(.small)
                Text("Indexing \(model.indexStatusText)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text("\(model.indexedCount.formatted()) indexed")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if !model.hits.isEmpty {
                Text("\(model.hits.count) results \u{00B7} \(model.lastSearchMillis)ms")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button {
                showSources = true
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .help("Manage source folders")
            Button {
                model.reindex()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .disabled(model.isIndexing)
            .help("Re-scan source folders for new files")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
