import Foundation
import SwiftUI
import ShotFinderEngine

/// The app's single source of truth. Owns the engine, runs indexing and search off the
/// main thread, and publishes state the SwiftUI views observe.
@MainActor
final class AppModel: ObservableObject {

    // Search
    @Published var query: String = ""
    @Published var hits: [SearchHit] = []
    @Published var isSearching = false
    @Published var lastSearchMillis: Int = 0

    // Selection (ids of selected hits, for multi-drag and highlight).
    @Published var selectedIDs: Set<Int64> = []

    // How results are laid out: a visual grid or a dense scannable list.
    enum ResultLayout: String { case grid, list }
    @Published var resultLayout: ResultLayout = .grid

    // Filters. Changing any of these re-runs the current search.
    @Published var filters = SearchFilters() {
        didSet { if filters != oldValue { scheduleSearch() } }
    }

    // Sort order. Flipping this re-runs the current search immediately (no debounce needed,
    // it is a deliberate click rather than typing).
    @Published var sortMode: SortMode = .relevance {
        didSet { if sortMode != oldValue, hasActiveSearch { Task { await runSearch(query, filters: filters) } } }
    }

    // Index
    @Published var indexedCount: Int = 0
    @Published var isIndexing = false
    @Published var indexProgress: Double = 0
    @Published var indexStatusText: String = ""

    // Config
    @Published var screenshotsFolder: URL
    @Published var embeddingAvailable = false

    // Library snapshot for the empty-state welcome view.
    @Published var stats: LibraryStats?

    // Auto-index
    @Published var autoIndexEnabled = true {
        didSet { autoIndexEnabled ? startWatching() : stopWatching() }
    }

    private let store: IndexStore
    private let embedder: Embedder
    private let searchEngine: SearchEngine
    private let indexer: Indexer

    private var searchTask: Task<Void, Never>?
    private var watcher: FolderWatcher?

    init() {
        // The index lives in Application Support, same location the CLI used, so the
        // 8,450 screenshots already indexed are picked up immediately.
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShotFinder", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let dbPath = appSupport.appendingPathComponent("index.sqlite").path

        // A stored bookmark or default to ~/Screenshots.
        let defaultFolder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Screenshots", isDirectory: true)
        self.screenshotsFolder = defaultFolder

        // Force-unwrap is acceptable here: if the index cannot open, the app cannot function,
        // and we want to fail loudly in development rather than limp along.
        self.store = try! IndexStore(path: dbPath)
        self.embedder = Embedder()
        self.searchEngine = SearchEngine(store: store, embedder: embedder)
        self.indexer = Indexer(store: store, embedder: embedder)

        self.embeddingAvailable = embedder.isAvailable
        self.indexedCount = (try? store.count()) ?? 0

        if autoIndexEnabled { startWatching() }
        refreshStats()
    }

    /// Recompute the library snapshot off the main thread. Called on launch and after indexing,
    /// since new captures change the counts and date range.
    func refreshStats() {
        let store = self.store
        Task.detached { [weak self] in
            let snapshot = try? store.stats(now: Date())
            await self?.setStats(snapshot)
        }
    }

    private func setStats(_ snapshot: LibraryStats?) {
        stats = snapshot
    }

    // MARK: - Auto-index

    /// Watch the screenshots folder and re-index incrementally when new captures appear.
    /// The indexer skips unchanged files via its fingerprint ledger, so a change event that
    /// added one screenshot costs one image of work, not a full rescan.
    private func startWatching() {
        watcher?.stop()
        let folder = screenshotsFolder
        let watcher = FolderWatcher(url: folder) { [weak self] in
            Task { @MainActor in self?.reindex(quiet: true) }
        }
        watcher.start()
        self.watcher = watcher
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    // MARK: - Search

    /// Whether there is anything to search for: text, or at least one active filter.
    var hasActiveSearch: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || !filters.isEmpty
    }

    /// Debounced search. Called on every keystroke and whenever a filter changes; cancels
    /// the in-flight search.
    func scheduleSearch() {
        searchTask?.cancel()
        let currentQuery = query
        let currentFilters = filters
        guard hasActiveSearch else {
            hits = []
            return
        }
        searchTask = Task { [weak self] in
            // 350ms debounce. At ~50 wpm keystrokes land every ~240ms, so a shorter delay fires
            // mid-word and searches half-typed queries. 350ms comfortably outlasts the gap
            // between keystrokes, so the search waits until you actually pause, yet still feels
            // instant once you stop typing.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await self?.runSearch(currentQuery, filters: currentFilters)
        }
    }

    private func runSearch(_ q: String, filters: SearchFilters) async {
        isSearching = true
        let engine = searchEngine
        let sort = sortMode
        let start = Date()
        let results: [SearchHit] = await Task.detached {
            (try? engine.search(q, filters: filters, sort: sort, limit: 60)) ?? []
        }.value
        guard !Task.isCancelled, q == query, filters == self.filters, sort == sortMode else { return }
        hits = results
        // Drop selections that are no longer in the result set so a drag never grabs a stale hit.
        let visibleIDs = Set(results.map { $0.id })
        selectedIDs.formIntersection(visibleIDs)
        lastSearchMillis = Int(Date().timeIntervalSince(start) * 1000)
        isSearching = false
    }

    // MARK: - Tiered results for the UI

    /// Hits whose text contains the query. Shown first, under an "Exact matches" header.
    var exactHits: [SearchHit] { hits.filter { $0.tier == .exact } }

    /// Semantically similar hits with no shared text. Shown under a "Related" header.
    var relatedHits: [SearchHit] { hits.filter { $0.tier == .related } }

    // MARK: - Indexing

    func reindex(quiet: Bool = false) {
        guard !isIndexing else { return }
        isIndexing = true
        indexProgress = 0
        indexStatusText = quiet ? "Checking for new screenshots..." : "Scanning..."

        let indexer = self.indexer
        let folder = self.screenshotsFolder

        Task.detached { [weak self] in
            _ = try? indexer.index(folder: folder) { progress in
                Task { @MainActor in
                    guard let self else { return }
                    let done = progress.processed + progress.skipped
                    self.indexProgress = progress.total > 0 ? Double(done) / Double(progress.total) : 0
                    self.indexStatusText = "\(done) / \(progress.total)"
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isIndexing = false
                self.indexStatusText = ""
                self.indexedCount = (try? self.store.count()) ?? 0
                self.refreshStats()
                if !self.query.isEmpty { self.scheduleSearch() }
            }
        }
    }

    // MARK: - Selection

    func isSelected(_ hit: SearchHit) -> Bool { selectedIDs.contains(hit.id) }

    /// Handle a click on a card. Plain click selects just this one; Cmd-click toggles it in a
    /// multi-selection; Shift is treated like Cmd here (range selection would need index math
    /// the grid does not expose, so additive is the pragmatic behavior).
    func handleClick(_ hit: SearchHit, additive: Bool) {
        if additive {
            if selectedIDs.contains(hit.id) { selectedIDs.remove(hit.id) }
            else { selectedIDs.insert(hit.id) }
        } else {
            selectedIDs = [hit.id]
        }
    }

    /// The file URLs to drag. If the dragged card is part of the current selection, drag the
    /// whole selection; otherwise drag just that one (and make it the selection).
    func dragURLs(startingFrom hit: SearchHit) -> [URL] {
        if !selectedIDs.contains(hit.id) {
            selectedIDs = [hit.id]
        }
        let ids = selectedIDs
        return hits
            .filter { ids.contains($0.id) }
            .map { URL(fileURLWithPath: $0.screenshot.path) }
    }

    // MARK: - Actions on a hit

    func reveal(_ hit: SearchHit) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.screenshot.path)])
    }

    func open(_ hit: SearchHit) {
        NSWorkspace.shared.open(URL(fileURLWithPath: hit.screenshot.path))
    }
}
