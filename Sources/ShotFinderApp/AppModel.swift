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

    /// Precision mode. When on, search returns only results that literally contain the query
    /// (no semantic "related" tier, no partial-word matching). A deliberate click, so it re-runs
    /// the current search immediately like the sort control does.
    @Published var exactSearch = false {
        didSet { if exactSearch != oldValue, hasActiveSearch { Task { await runSearch(query, filters: filters) } } }
    }

    // Index
    @Published var indexedCount: Int = 0
    @Published var isIndexing = false
    @Published var indexProgress: Double = 0
    @Published var indexStatusText: String = ""

    // Config
    @Published var embeddingAvailable = false

    // Library snapshot for the empty-state welcome view.
    @Published var stats: LibraryStats?

    // Auto-index
    @Published var autoIndexEnabled = true {
        didSet { autoIndexEnabled ? sources.resumeWatching() : sources.pauseWatching() }
    }

    // Per-source indexed counts, for the Sources panel.
    @Published var sourceCounts: [String: Int] = [:]

    /// The most common recognized image labels in the library, most frequent first, for the
    /// Content filter menu. Refreshed after indexing so newly recognized content appears.
    @Published var topLabels: [LabelCount] = []

    // Photos (iPhone screenshots via iCloud) as an opt-in source.
    @Published var photosEnabled = UserDefaults.standard.bool(forKey: "shotfinder.photos.enabled")
    @Published var isIndexingPhotos = false
    @Published var photosProgressText = ""

    /// The user's source folders and their filesystem watchers.
    let sources = SourcesManager()

    private let store: IndexStore
    private let embedder: Embedder
    private let searchEngine: SearchEngine
    private let indexer: Indexer
    private lazy var photosIndexer = PhotosIndexer(store: store, embedder: embedder)

    private var searchTask: Task<Void, Never>?

    init() {
        // The index lives in Application Support, same location the CLI used, so the
        // 8,450 screenshots already indexed are picked up immediately.
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShotFinder", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let dbPath = appSupport.appendingPathComponent("index.sqlite").path

        // Open the index, recovering gracefully if it is corrupt or unwritable. The index is a
        // rebuildable cache of the source folders, never the only copy of anything, so if it
        // cannot be opened we move the bad file aside and start fresh rather than crash. The
        // library re-indexes on next scan.
        self.store = AppModel.openIndex(at: dbPath)
        self.embedder = Embedder()
        self.searchEngine = SearchEngine(store: store, embedder: embedder)
        self.indexer = Indexer(store: store, embedder: embedder)

        self.embeddingAvailable = embedder.isAvailable
        self.indexedCount = (try? store.count()) ?? 0

        // Re-index (incrementally) whenever any watched source changes on disk.
        sources.onChange = { [weak self] in self?.reindex(quiet: true) }
        if !autoIndexEnabled { sources.pauseWatching() }

        refreshStats()
        refreshSourceCounts()
        refreshTopLabels()
    }

    /// Reload the per-source indexed counts for the Sources panel.
    func refreshSourceCounts() {
        let store = self.store
        Task.detached { [weak self] in
            let counts = (try? store.countsBySource()) ?? [:]
            await self?.setSourceCounts(counts)
        }
    }

    private func setSourceCounts(_ counts: [String: Int]) {
        sourceCounts = counts
    }

    /// The number of labels offered in the Content filter menu. Enough to cover the common
    /// content in a library without turning the menu into an unscannable wall. Nonisolated: it is
    /// a plain constant read from a background task, so it needs no actor isolation.
    private nonisolated static let contentFilterLabelLimit = 24

    func refreshTopLabels() {
        let store = self.store
        Task.detached { [weak self] in
            let labels = (try? store.topLabels(limit: Self.contentFilterLabelLimit)) ?? []
            await self?.setTopLabels(labels)
        }
    }

    private func setTopLabels(_ labels: [LabelCount]) {
        topLabels = labels
    }

    /// Open the index at `path`, recovering from a corrupt or unreadable file by moving it aside
    /// and creating a fresh one. The index is a rebuildable cache, so this loses no user data.
    private static func openIndex(at path: String) -> IndexStore {
        do {
            return try IndexStore(path: path)
        } catch {
            log.error("Index failed to open (\(error.localizedDescription, privacy: .public)); quarantining and rebuilding.")
            quarantine(path: path)
            do {
                return try IndexStore(path: path)
            } catch {
                // Second failure means the environment itself is unusable (e.g. no write access
                // to Application Support). Surface it clearly rather than limp along.
                log.fault("Index could not be created after recovery: \(error.localizedDescription, privacy: .public)")
                fatalError("ShotFinder cannot create its index at \(path): \(error.localizedDescription)")
            }
        }
    }

    /// Move a bad index file (and its WAL sidecars) aside so a fresh one can be created. Best
    /// effort; failures here are non-fatal because the subsequent open will report the real state.
    private static func quarantine(path: String) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let from = path + suffix
            guard fm.fileExists(atPath: from) else { continue }
            try? fm.moveItem(atPath: from, toPath: "\(from).corrupt-\(stamp)")
        }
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

    private func runSearch(_ q: String, filters unscoped: SearchFilters) async {
        isSearching = true
        let engine = searchEngine
        let sort = sortMode
        let exact = exactSearch
        // Always scope search to visible sources (enabled folders + Photos if on) so disabled
        // sources never appear in results, without touching their index.
        var filters = unscoped
        filters.allowedSources = visibleSourceKeys
        let start = Date()
        let results: [SearchHit] = await Task.detached {
            (try? engine.search(q, filters: filters, sort: sort, exact: exact, limit: 60)) ?? []
        }.value
        guard !Task.isCancelled, q == query, unscoped == self.filters, sort == sortMode, exact == exactSearch else { return }
        hits = results
        // Drop selections that are no longer in the result set so a drag never grabs a stale hit.
        let visibleIDs = Set(results.map { $0.id })
        selectedIDs.formIntersection(visibleIDs)
        lastSearchMillis = Int(Date().timeIntervalSince(start) * 1000)
        isSearching = false
    }

    /// Whether to show a per-item source tag. Only meaningful once there is more than one source;
    /// with a single folder every tag would say the same thing.
    var showsSourceTags: Bool { sources.sources.count > 1 }

    /// The short display name for a source path, for tags on cards and rows.
    func sourceName(for path: String) -> String {
        (path as NSString).lastPathComponent
    }

    // MARK: - Tiered results for the UI

    /// Hits whose text contains the query. Shown first, under an "Exact matches" header.
    var exactHits: [SearchHit] { hits.filter { $0.tier == .exact } }

    /// Semantically similar hits with no shared text. Shown under a "Related" header.
    var relatedHits: [SearchHit] { hits.filter { $0.tier == .related } }

    // MARK: - Indexing

    /// Index every enabled source, one folder at a time, showing which folder is being scanned
    /// and its progress. The indexer skips unchanged files via its fingerprint ledger, so an
    /// auto-triggered re-scan after one new screenshot is nearly free.
    func reindex(quiet: Bool = false) {
        guard !isIndexing else { return }
        isIndexing = true
        indexProgress = 0
        indexStatusText = quiet ? "Checking for new files..." : "Scanning..."

        let indexer = self.indexer
        let folders = sources.enabledURLs

        let store = self.store
        Task.detached { [weak self] in
            // A pending label backfill reprocesses every file this pass. Note it before indexing so
            // we can clear it only after all sources are done, not folder by folder.
            let wasBackfilling = store.needsLabelBackfill
            for folder in folders {
                let name = folder.lastPathComponent
                _ = try? indexer.index(folder: folder) { progress in
                    Task { @MainActor in
                        guard let self else { return }
                        let done = progress.processed + progress.skipped
                        self.indexProgress = progress.total > 0 ? Double(done) / Double(progress.total) : 0
                        self.indexStatusText = "\(name): \(done) / \(progress.total)"
                    }
                }
            }
            // Every enabled source has now been reprocessed, so the backfill is complete. Clearing
            // the flag returns subsequent runs to the fast resume-ledger path.
            if wasBackfilling { try? store.markLabelBackfillComplete() }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isIndexing = false
                self.indexStatusText = ""
                self.indexedCount = (try? self.store.count()) ?? 0
                self.refreshStats()
                self.refreshSourceCounts()
                self.refreshTopLabels()
                if !self.query.isEmpty { self.scheduleSearch() }
            }
        }
    }

    // MARK: - Source management

    /// Add a folder as a source and index it. When it is a large folder, the caller should have
    /// already confirmed with the user.
    func addSource(_ url: URL) {
        sources.add(url)
        reindex()
    }

    /// Remove a source. Its indexed rows are pruned so results and counts stay honest.
    func removeSource(_ source: Source) {
        let store = self.store
        sources.remove(source)
        Task.detached { [weak self] in
            try? store.deleteSource(source.url.path)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.indexedCount = (try? self.store.count()) ?? 0
                self.refreshStats()
                self.refreshSourceCounts()
                self.refreshTopLabels()
                if self.hasActiveSearch { self.scheduleSearch() }
            }
        }
    }

    /// Enable or disable a source. Disabling hides it from search (kept index); enabling shows it
    /// again and indexes any new files.
    func setSourceEnabled(_ enabled: Bool, for source: Source) {
        sources.setEnabled(enabled, for: source)
        if enabled { reindex() }
        refreshStats()
        if hasActiveSearch { scheduleSearch() }
    }

    // MARK: - Photos source

    /// The set of source keys currently visible in search: enabled folders, plus the Photos
    /// library when it is on.
    private var visibleSourceKeys: Set<String> {
        var keys = Set(sources.enabledPaths)
        if photosEnabled { keys.insert(PhotosIndexer.sourceKey) }
        return keys
    }

    /// Turn the Photos (iPhone screenshots) source on or off. Turning on prompts for Photos
    /// access if needed and indexes screenshots; turning off hides them but keeps the index.
    func setPhotosEnabled(_ enabled: Bool) {
        photosEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "shotfinder.photos.enabled")
        if enabled {
            indexPhotos()
        } else {
            refreshStats()
            if hasActiveSearch { scheduleSearch() }
        }
    }

    /// Pull iPhone screenshots from Photos and index them. Safe to call repeatedly; already
    /// indexed screenshots are skipped.
    func indexPhotos() {
        guard !isIndexingPhotos else { return }
        isIndexingPhotos = true
        photosProgressText = "Connecting to Photos\u{2026}"
        Task {
            await photosIndexer.index { [weak self] progress in
                Task { @MainActor in
                    guard let self else { return }
                    self.photosProgressText = progress.total > 0
                        ? "Photos: \(progress.done) / \(progress.total)"
                        : "No screenshots found in Photos"
                }
            }
            self.isIndexingPhotos = false
            self.photosProgressText = ""
            self.indexedCount = (try? self.store.count()) ?? 0
            self.refreshStats()
            self.refreshSourceCounts()
            self.refreshTopLabels()
            if self.hasActiveSearch { self.scheduleSearch() }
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

    var isPhotosHit: (SearchHit) -> Bool { { $0.screenshot.path.hasPrefix("photos://") } }

    func reveal(_ hit: SearchHit) {
        if isPhotosHit(hit) {
            // A Photos asset is not a file to reveal in Finder; preview it instead.
            PreviewController.shared.preview(hit)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.screenshot.path)])
        }
    }

    /// Double-click action. Files open in their default app; Photos-library screenshots (which
    /// are not files and cannot be "opened" by path) fall back to Quick Look preview, which
    /// avoids the dead-end "no application to open photos://" error.
    func open(_ hit: SearchHit) {
        if isPhotosHit(hit) {
            PreviewController.shared.preview(hit)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: hit.screenshot.path))
        }
    }

    /// Quick Look preview (spacebar / preview button): fast, in-app, and the graceful path for
    /// anything the system cannot open, including Photos-library screenshots.
    func preview(_ hit: SearchHit) {
        PreviewController.shared.toggle(hit)
    }

    /// Preview whatever single item is selected, for the spacebar shortcut.
    func previewSelection() {
        guard selectedIDs.count == 1, let id = selectedIDs.first,
              let hit = hits.first(where: { $0.id == id }) else { return }
        PreviewController.shared.toggle(hit)
    }
}
