import Foundation
import Observation
import UIKit

/// Integration coordinator for the library. Owns and wires the focused observable sub-stores:
///
/// | Sub-store | Responsibility | Typical readers |
/// |---|---|---|
/// | `catalog: CatalogStore` | catalog metadata, O(1) indexes, SWR derived groupings, shelves, sync status | Bookshelf / Discover / Series |
/// | `readingState: ReadingStateStore` | per-book `BookReadingState`, history, bookmarks, continue-reading | covers, progress bars, Reader |
/// | `settingsStore: SettingsStore` | `ReaderSettings` + appearance, `UserDefaults` persistence | Settings, Reader, theme |
/// | `downloadManager: DownloadManager` | per-book `BookDownloadProgress`, local files, byte totals | download badges, Downloads |
///
/// Views should read the narrowest sub-store they need. `LibraryStore` keeps the previous facade API
/// (forwarding to the sub-stores) so call sites can migrate incrementally, and performs every mutation
/// (sync, import, progress, delete, bookmarks, shelves) so persistence and index maintenance stay consistent.
@Observable
@MainActor
public final class LibraryStore {
    public let catalog: CatalogStore
    public let readingState: ReadingStateStore
    public let settingsStore: SettingsStore
    public let downloadManager: DownloadManager
    public let jellyfinClient: JellyfinClient
    /// Synchronous main-context SwiftData access (small reads / tests). App writes go through the background writer.
    public let dataStore: ShioriSwiftDataStore?

    /// Batch local EPUB optimization progress (observed by Settings -> Storage & OptimizationProgressSheet).
    public internal(set) var isOptimizingDownloads = false
    public internal(set) var optimizationCompletedCount = 0
    public internal(set) var optimizationTotalCount = 0
    public internal(set) var optimizationItems: [BookOptimizationItem] = []
    public internal(set) var activeOptimizationQuality: DownloadQuality?
    public internal(set) var optimizationTotalOriginalBytes: Int64 = 0
    public internal(set) var optimizationTotalSavedBytes: Int64 = 0

    @ObservationIgnored let writer: ShioriPersistenceWriter?
    @ObservationIgnored let defaults: UserDefaults?
    @ObservationIgnored let legacyStateURL: URL?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored var optimizationTask: Task<BatchOptimizationSummary, Never>?
    /// Last book whose progress changed; a *different* book becoming active re-sorts derived groupings once.
    @ObservationIgnored var lastActiveBookId: String?
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    static let sanitizedVersionKey = "shiori.catalogSanitizedVersion"

    /// - Parameters:
    ///   - inMemoryStore: `true` for tests/previews: in-memory SwiftData, no `UserDefaults`, no legacy JSON,
    ///     no launch load (the store starts empty and `isLoaded == true` immediately).
    ///   - defaults: Settings backing store (ignored when `inMemoryStore` is `true`).
    public init(
        jellyfinClient: JellyfinClient,
        downloadManager: DownloadManager,
        inMemoryStore: Bool = false,
        defaults: UserDefaults? = .standard
    ) {
        self.jellyfinClient = jellyfinClient
        self.downloadManager = downloadManager
        let resolvedDefaults = inMemoryStore ? nil : defaults
        self.defaults = resolvedDefaults
        self.settingsStore = SettingsStore(defaults: resolvedDefaults)
        self.catalog = CatalogStore()
        self.readingState = ReadingStateStore()
        self.readingState.catalog = catalog

        let container = try? ShioriPersistenceSchema.makeContainer(inMemory: inMemoryStore)
        self.dataStore = container.map { ShioriSwiftDataStore(container: $0) }
        self.writer = container.map { ShioriPersistenceWriter(container: $0) }

        if inMemoryStore {
            self.legacyStateURL = nil
            catalog.isLoaded = true
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            self.legacyStateURL = docs?.appendingPathComponent("shiori_library_state.json")
            loadTask = Task { [weak self] in
                await self?.loadPersistedState()
            }
            observeAppLifecycle()
        }
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Flushes queued writes + Jellyfin progress when backgrounding and re-scans local files on foreground,
    /// independent of view wiring (so the last page turn is never lost to the write-coalescing delay).
    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushForBackground()
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAppDidBecomeActive()
            }
        })
    }

    private func flushForBackground() {
        let app = UIApplication.shared
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = app.beginBackgroundTask(withName: "shiori.flushPendingWrites") {
            if taskId != .invalid {
                app.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }
        Task { @MainActor in
            await self.flushPendingWrites()
            if taskId != .invalid {
                app.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }
    }

    // MARK: - Facade (back-compat forwarding)

    /// All books (live). Setting replaces the whole catalog and rebuilds derived caches **synchronously**
    /// (intended for tests / bulk replacement; it does not persist — call `saveState()` if needed).
    public var books: [MangaItem] {
        get { catalog.books }
        set {
            catalog.replaceAll(newValue, rebuildSynchronously: true)
            readingState.load(books: newValue, bookmarks: readingState.bookmarks, history: readingState.history)
        }
    }

    public var bookmarks: [ShioriBookmark] { readingState.bookmarks }
    public var history: [ReadingHistoryEntry] { readingState.history }
    public var shelves: [CustomShelf] { catalog.shelves }

    public var settings: ReaderSettings {
        get { settingsStore.settings }
        set { settingsStore.settings = newValue }
    }

    public var isSyncingJellyfin: Bool { catalog.isSyncingJellyfin }
    public var lastSyncMessage: String? { catalog.lastSyncMessage }
    public var lastSyncFailed: Bool { catalog.lastSyncFailed }
    /// `false` until persisted books have been loaded at launch (avoid treating an empty list as "no library").
    public var isLoaded: Bool { catalog.isLoaded }

    public var allSeriesGroups: [MangaSeriesGroup] { catalog.allSeriesGroups }
    public var allAuthorGroups: [MangaSeriesGroup] { catalog.allAuthorGroups }
    public var discoverAuthorGroups: [MangaSeriesGroup] { catalog.discoverAuthorGroups }
    public var discoverTitleGroups: [MangaSeriesGroup] { catalog.discoverTitleGroups }
    public var seriesIndex: [String: [String]] { catalog.seriesIndex }
    public var authorIndex: [String: [String]] { catalog.authorIndex }
    public var bookmarksByBookId: [String: [ShioriBookmark]] { readingState.bookmarksByBookId }
    public var booksById: [String: MangaItem] { catalog.booksById }

    public func recentlyAddedSeries(limit: Int = 12) -> [MangaSeriesGroup] { catalog.recentlyAddedSeries(limit: limit) }
    public func recommendedSeries(limit: Int = 12) -> [MangaSeriesGroup] { catalog.recommendedSeries(limit: limit) }
    public func randomSeries(seed: UInt64, limit: Int = 12) -> [MangaSeriesGroup] { catalog.randomSeries(seed: seed, limit: limit) }
    public func seriesBooks(named name: String) -> [MangaItem] { catalog.seriesBooks(named: name) }
    public func authorBooks(named name: String) -> [MangaItem] { catalog.authorBooks(named: name) }

    /// O(1) live lookup (always current reading progress). Use before opening the reader from any cached group.
    public func book(id: String) -> MangaItem? { catalog.book(id: id) }
    /// Live copy of `book` (or `book` itself if it was removed).
    public func live(_ item: MangaItem) -> MangaItem { catalog.live(item) }
    public func readingState(for bookId: String) -> BookReadingState { readingState.state(for: bookId) }

    public var continueReadingBooks: [MangaItem] { readingState.continueReadingBooks }

    /// Bookmarks of a book sorted by page (O(1)).
    public func bookmarks(for bookId: String) -> [ShioriBookmark] { readingState.bookmarks(forBookId: bookId) }
    /// O(1) bookmark lookup for a page.
    public func bookmark(for bookId: String, pageIndex: Int) -> ShioriBookmark? {
        readingState.bookmark(forBookId: bookId, pageIndex: pageIndex)
    }
    public func bookmark(forBookId bookId: String, pageIndex: Int) -> ShioriBookmark? {
        readingState.bookmark(forBookId: bookId, pageIndex: pageIndex)
    }

    /// Synchronously recomputes derived groupings (tests / maintenance only).
    public func rebuildDerivedCachesNow() { catalog.rebuildDerivedCachesNow() }
    /// Kicks off a background derivation pass (normally automatic).
    public func prewarmCatalogCachesInBackground() { catalog.scheduleRevalidate() }
    public func waitForDerivedCaches() async { await catalog.waitForDerivedCaches() }

    /// Suspends until the launch load has completed.
    public func waitUntilLoaded() async {
        await loadTask?.value
    }

    // MARK: - Persistence Control

    /// Commits all queued SwiftData writes and pushes pending Jellyfin progress. Call on reader close / backgrounding.
    public func flushPendingWrites() async {
        jellyfinClient.flushPendingProgressSync()
        await writer?.flush()
    }

    /// Non-blocking variant of `flushPendingWrites()` (hands the pending batch to the background actor now).
    public func flushPendingWritesNow() {
        jellyfinClient.flushPendingProgressSync()
        writer?.drainNow()
    }

    /// Call when the app returns to the foreground: re-scans local files (async) for size / existence changes.
    public func handleAppDidBecomeActive() {
        downloadManager.refreshLocalFileIndex()
    }

    public func saveSettings() {
        settingsStore.save()
    }

    /// Persists settings and (diff-only) every book + shelves.
    public func saveState() {
        settingsStore.save()
        writer?.upsertBooks(catalog.peekAll())
        let shelves = catalog.shelves
        writer?.enqueue { $0.replaceShelves(shelves) }
    }
}
