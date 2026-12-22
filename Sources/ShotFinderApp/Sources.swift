import Foundation
import ShotFinderEngine

/// A folder ShotFinder indexes and searches. Its `url.path` is the source key stored on every
/// row from that folder, so enabling/disabling and filtering by source is just matching that key.
struct Source: Identifiable, Codable, Equatable {
    var id: String { url.path }
    var url: URL
    /// Whether this source is included in indexing and search. Disabling hides it without
    /// discarding its index, so re-enabling is instant.
    var isEnabled: Bool

    /// A short human name for the folder, e.g. "Downloads", "Screenshots".
    var displayName: String { url.lastPathComponent }
}

/// Owns the user's set of source folders: the persisted list, plus a live filesystem watcher per
/// enabled source. Kept separate from indexing/search so `AppModel` composes it rather than
/// growing another responsibility.
@MainActor
@Observable
final class SourcesManager {

    private(set) var sources: [Source]

    /// Fired (debounced by each watcher) when any enabled source changes on disk, so the owner
    /// can kick off an incremental re-index.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private var watchers: [String: FolderWatcher] = [:]
    @ObservationIgnored private let defaultsKey = "shotfinder.sources.v1"
    @ObservationIgnored private var watchingPaused = false

    init() {
        self.sources = SourcesManager.load(key: defaultsKey)
        restartWatchers()
    }

    // MARK: - Query

    /// Paths of the currently enabled sources, for filtering search to only what the user wants
    /// visible right now.
    var enabledPaths: [String] { sources.filter { $0.isEnabled }.map { $0.url.path } }

    /// URLs of enabled sources, in list order, for sequential indexing.
    var enabledURLs: [URL] { sources.filter { $0.isEnabled }.map { $0.url } }

    // MARK: - Mutation

    /// Add a folder as a source (or re-enable it if already present). No-op for a duplicate that
    /// is already enabled. Returns true if the set changed.
    @discardableResult
    func add(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        if let index = sources.firstIndex(where: { $0.url.path == standardized.path }) {
            guard !sources[index].isEnabled else { return false }
            sources[index].isEnabled = true
        } else {
            sources.append(Source(url: standardized, isEnabled: true))
        }
        persistAndRewatch()
        return true
    }

    /// Remove a source from the list entirely. Its indexed rows are not touched here; the owner
    /// decides whether to prune them.
    func remove(_ source: Source) {
        sources.removeAll { $0.id == source.id }
        persistAndRewatch()
    }

    /// Toggle a source on or off. Off means hidden from search but its index is kept, so turning
    /// it back on is instant.
    func setEnabled(_ enabled: Bool, for source: Source) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[index].isEnabled = enabled
        persistAndRewatch()
    }

    // MARK: - Watchers

    /// Stop all watchers (auto-index turned off). Re-enabled by `resumeWatching`.
    func pauseWatching() {
        watchingPaused = true
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
    }

    /// Resume watching enabled sources (auto-index turned on).
    func resumeWatching() {
        watchingPaused = false
        restartWatchers()
    }

    private func restartWatchers() {
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
        guard !watchingPaused else { return }
        for source in sources where source.isEnabled {
            let watcher = FolderWatcher(url: source.url) { [weak self] in
                Task { @MainActor in self?.onChange?() }
            }
            watcher.start()
            watchers[source.id] = watcher
        }
    }

    private func persistAndRewatch() {
        SourcesManager.save(sources, key: defaultsKey)
        restartWatchers()
    }

    // MARK: - Persistence

    private static func load(key: String) -> [Source] {
        // First run: seed with the classic Screenshots folder so behavior is unchanged for
        // existing users, whose entire index came from there.
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([Source].self, from: data),
              !decoded.isEmpty
        else {
            let screenshots = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Screenshots", isDirectory: true)
            return [Source(url: screenshots, isEnabled: true)]
        }
        return decoded
    }

    private static func save(_ sources: [Source], key: String) {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
