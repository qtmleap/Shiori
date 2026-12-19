import Foundation
import Observation
import UIKit

public enum ShelfFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case reading
    case completed
    case favorites
    case downloaded

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return ShioriL10n.text("すべて")
        case .unread: return ShioriL10n.text("未読")
        case .reading: return ShioriL10n.text("読書中")
        case .completed: return ShioriL10n.text("読了")
        case .favorites: return ShioriL10n.text("お気に入り")
        case .downloaded: return ShioriL10n.text("DL済")
        }
    }
}

public enum ShelfGrouping: String, CaseIterable, Identifiable, Sendable {
    case series
    case author
    case genre
    case year
    case none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .series: return ShioriL10n.text("シリーズ別")
        case .author: return ShioriL10n.text("作者別")
        case .genre: return ShioriL10n.text("ジャンル別")
        case .year: return ShioriL10n.text("発行年別")
        case .none: return ShioriL10n.text("まとめなし")
        }
    }

    public var icon: String {
        switch self {
        case .series: return "square.stack.3d.up"
        case .author: return "person.2"
        case .genre: return "tag"
        case .year: return "calendar"
        case .none: return "rectangle.grid.3x2"
        }
    }
}

public enum ShelfSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recentlyRead
    case titleAscending
    case titleDescending
    case authorAscending
    case yearNewest
    case yearOldest
    case dateAddedNewest

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .recentlyRead: return ShioriL10n.text("最近読んだ順")
        case .titleAscending: return ShioriL10n.text("タイトル (昇順)")
        case .titleDescending: return ShioriL10n.text("タイトル (降順)")
        case .authorAscending: return ShioriL10n.text("作者順")
        case .yearNewest: return ShioriL10n.text("発行年 (新しい順)")
        case .yearOldest: return ShioriL10n.text("発行年 (古い順)")
        case .dateAddedNewest: return ShioriL10n.text("追加順")
        }
    }
}

private struct PersistedShioriState: Codable {
    var books: [MangaItem]
    var bookmarks: [ShioriBookmark]
    var history: [ReadingHistoryEntry]
    var shelves: [CustomShelf]
    var settings: ReaderSettings
    var didSeedSamples: Bool
}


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
    public private(set) var isOptimizingDownloads = false
    public private(set) var optimizationCompletedCount = 0
    public private(set) var optimizationTotalCount = 0
    public private(set) var optimizationItems: [BookOptimizationItem] = []
    public private(set) var activeOptimizationQuality: DownloadQuality?
    public private(set) var optimizationTotalOriginalBytes: Int64 = 0
    public private(set) var optimizationTotalSavedBytes: Int64 = 0

    /// Overall fractional progress (`0.0...1.0`) across all books including the active book's page progress.
    public var optimizationOverallFraction: Double {
        guard optimizationTotalCount > 0 else { return 0.0 }
        var sum = 0.0
        for item in optimizationItems {
            switch item.status {
            case .pending:
                break
            case .processing(let p):
                sum += min(max(p, 0.0), 1.0)
            case .completed, .unchanged, .failed:
                sum += 1.0
            }
        }
        return min(max(sum / Double(optimizationTotalCount), 0.0), 1.0)
    }

    public struct BookOptimizationItem: Identifiable, Sendable, Equatable {
        public enum Status: Sendable, Equatable {
            case pending
            case processing(progress: Double)
            case completed(originalBytes: Int64, optimizedBytes: Int64)
            case unchanged(bytes: Int64)
            case failed
        }

        public let id: String
        public let title: String
        public let originalBytes: Int64
        public var status: Status

        public init(id: String, title: String, originalBytes: Int64, status: Status = .pending) {
            self.id = id
            self.title = title
            self.originalBytes = originalBytes
            self.status = status
        }

        /// Percentage saved (`0...100`), or `nil` if not completed with savings.
        public var savedPercent: Double? {
            guard case .completed(let orig, let opt) = status, orig > 0, opt < orig else { return nil }
            return Double(orig - opt) / Double(orig) * 100.0
        }
    }

    public struct BatchOptimizationSummary: Sendable, Equatable {
        public let optimizedCount: Int
        public let skippedCount: Int
        public let savedBytes: Int64
        public let wasCancelled: Bool
    }

    @ObservationIgnored private let writer: ShioriPersistenceWriter?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let legacyStateURL: URL?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var optimizationTask: Task<BatchOptimizationSummary, Never>?
    /// Last book whose progress changed; a *different* book becoming active re-sorts derived groupings once.
    @ObservationIgnored private var lastActiveBookId: String?
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    private static let sanitizedVersionKey = "shiori.catalogSanitizedVersion"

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

    // MARK: - Launch Load (background)

    private struct LoadedState: Sendable {
        var books: [MangaItem]
        var derived: [String: BookDerived]
        var snapshot: CatalogDerivedSnapshot
        var bookmarks: [ShioriBookmark]
        var history: [ReadingHistoryEntry]
        var shelves: [CustomShelf]
        var sanitizedChanges: [MangaItem]
        var legacySettings: ReaderSettings?
        var legacyDidSeed: Bool?
        var fromLegacy: Bool
    }

    private func loadPersistedState() async {
        defer {
            catalog.isLoaded = true
        }
        guard let writer else { return }
        let actor = await writer.persistenceActor()
        let snapshot = await actor.loadSnapshot()
        let needsSanitize = (defaults?.integer(forKey: Self.sanitizedVersionKey) ?? 0) < LibrarySyncPlanner.catalogSchemaVersion
        let legacyURL = legacyStateURL
        let unknownAuthor = ShioriL10n.text("作者不明")

        let loaded: LoadedState? = await Task.detached(priority: .userInitiated) {
            var books = snapshot.books
            var bookmarks = snapshot.bookmarks
            var history = snapshot.history
            var shelves = snapshot.shelves
            var legacySettings: ReaderSettings?
            var legacyDidSeed: Bool?
            var fromLegacy = false
            var sanitize = needsSanitize

            if books.isEmpty {
                // One-time migration from the legacy JSON file.
                guard let legacyURL,
                      let data = try? Data(contentsOf: legacyURL),
                      let state = try? JSONDecoder().decode(PersistedShioriState.self, from: data) else {
                    return nil
                }
                books = state.books
                bookmarks = state.bookmarks
                history = state.history
                shelves = state.shelves.filter { $0.id != "shelf-reading" && $0.id != "shelf-favorites" }
                legacySettings = state.settings
                legacyDidSeed = state.didSeedSamples
                fromLegacy = true
                sanitize = true
            }

            var changes: [MangaItem] = []
            if sanitize {
                for i in books.indices {
                    let cleaned = LibrarySyncPlanner.sanitizeBook(books[i])
                    if cleaned != books[i] {
                        books[i] = cleaned
                        changes.append(cleaned)
                    }
                }
            }
            let derived = CatalogComputation.derivedMap(for: books)
            // First derived snapshot is built here too, so the first frame after load already has groups.
            let snapshot = CatalogComputation.buildSnapshot(books: books, derived: derived, unknownAuthor: unknownAuthor, generation: 0)
            return LoadedState(
                books: books,
                derived: derived,
                snapshot: snapshot,
                bookmarks: bookmarks,
                history: history,
                shelves: shelves.isEmpty ? CustomShelf.defaultShelves : shelves,
                sanitizedChanges: fromLegacy ? books : changes,
                legacySettings: legacySettings,
                legacyDidSeed: legacyDidSeed,
                fromLegacy: fromLegacy
            )
        }.value

        if needsSanitize {
            defaults?.set(LibrarySyncPlanner.catalogSchemaVersion, forKey: Self.sanitizedVersionKey)
        }
        guard let loaded else { return }

        // Anything inserted before the load finished (e.g. an "Open in" import) is preserved.
        let preexisting = catalog.peekAll()
        var mergedBooks = loaded.books
        var mergedDerived = loaded.derived
        if !preexisting.isEmpty {
            let loadedIds = Set(mergedBooks.map(\.id))
            for book in preexisting where !loadedIds.contains(book.id) {
                mergedBooks.insert(book, at: 0)
                mergedDerived[book.id] = catalog.derived(forBookId: book.id) ?? BookDerived(book: book)
            }
        }
        if mergedBooks.count == loaded.books.count {
            catalog.replaceAll(mergedBooks, derived: mergedDerived, snapshot: loaded.snapshot)
        } else {
            catalog.replaceAll(mergedBooks, derived: mergedDerived)
        }
        catalog.shelves = loaded.shelves
        let mergedBookmarks = loaded.bookmarks + readingState.bookmarks.filter { mark in !loaded.bookmarks.contains { $0.id == mark.id } }
        readingState.load(books: mergedBooks, bookmarks: mergedBookmarks, history: loaded.history)

        if let legacySettings = loaded.legacySettings {
            settingsStore.settings = legacySettings
            settingsStore.didSeedSamples = loaded.legacyDidSeed ?? settingsStore.didSeedSamples
            settingsStore.save()
        }
        if !loaded.sanitizedChanges.isEmpty {
            writer.upsertBooks(loaded.sanitizedChanges)
        }
        if loaded.fromLegacy {
            let marks = loaded.bookmarks
            let history = loaded.history
            let shelves = loaded.shelves
            writer.enqueue { batch in
                marks.forEach { batch.upsertBookmark($0) }
                batch.replaceHistory(history)
                batch.replaceShelves(shelves)
            }
        }
        pruneSampleBooksIfRealLibraryExists()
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

    // MARK: - Jellyfin Folder Cache

    public func cachedJellyfinFolder(parentId: String) -> [JellyfinBaseItem] {
        guard let serverId = jellyfinClient.session?.serverId, let dataStore else { return [] }
        return dataStore.fetchCachedJellyfinFolder(serverId: serverId, parentId: parentId)
    }

    /// Small, infrequent write kept on the same (main) context as `cachedJellyfinFolder` reads to avoid
    /// cross-context staleness.
    public func cacheJellyfinFolder(parentId: String, items: [JellyfinBaseItem]) {
        guard let serverId = jellyfinClient.session?.serverId, let dataStore else { return }
        dataStore.saveJellyfinFolder(serverId: serverId, parentId: parentId, items: items)
    }

    // MARK: - Samples

    /// Removes bundled sample books (and their bookmarks/history) once real Jellyfin or local books exist.
    public func pruneSampleBooksIfRealLibraryExists() {
        let all = catalog.peekAll()
        guard all.contains(where: { $0.source != .sample }) else { return }
        let samples = all.filter { $0.source == .sample }
        guard !samples.isEmpty else { return }
        removeBooks(samples)
    }

    public func seedSampleEPUBs() {
        var created: [(book: MangaItem, derived: BookDerived?)] = []
        let existingFileNames = Set(catalog.peekAll().compactMap(\.localFileName))
        for spec in SampleEPUBGenerator.defaultSamples {
            let dest = downloadManager.booksDirectory.appendingPathComponent(spec.fileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? SampleEPUBGenerator.generateEPUB(spec: spec, at: dest)
            }
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let bookId = "sample-\(spec.fileName)"
            downloadManager.registerLocalFile(named: spec.fileName, bookId: bookId, sizeBytes: size)
            guard !existingFileNames.contains(spec.fileName) else { continue }
            let item = MangaItem(
                id: bookId,
                title: spec.title,
                seriesName: spec.seriesName,
                volumeNumber: spec.volumeNumber,
                author: spec.author,
                overview: nil,
                source: .sample,
                localFileName: spec.fileName,
                fileExtension: "epub",
                fileSizeBytes: size,
                currentPage: 0,
                totalPages: spec.pageCount,
                isCompleted: false,
                isFavorite: spec.volumeNumber == 1,
                preferredDirection: .rtl,
                shelfIds: spec.volumeNumber == 1 ? [] : ["shelf-tsundoku"],
                tags: ["サンプル", "EPUB 3.0", "右開き"]
            )
            created.append((item, nil))
        }
        catalog.insert(created, atFront: false)
        readingState.seed(created.map(\.book))
        settingsStore.didSeedSamples = true
        settingsStore.save()
        writer?.upsertBooks(created.map(\.book))
    }

    // MARK: - Local Import (background)

    private struct ImportedEPUB: Sendable {
        let item: MangaItem
        let derived: BookDerived
        let sizeBytes: Int64?
    }

    /// Copies and parses an EPUB off the main thread, then inserts it at the front of the library.
    /// The security scope stays open for the whole operation.
    public func importLocalEPUB(from securityScopedURL: URL) async throws -> MangaItem {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }
        let booksDirectory = downloadManager.booksDirectory

        let imported: ImportedEPUB = try await Task.detached(priority: .userInitiated) {
            let ext = securityScopedURL.pathExtension.lowercased().isEmpty ? "epub" : securityScopedURL.pathExtension.lowercased()
            let bookId = UUID().uuidString
            let destFileName = "\(bookId).\(ext)"
            let destURL = booksDirectory.appendingPathComponent(destFileName)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: securityScopedURL, to: destURL)
            let doc: EPUBDocument
            do {
                doc = try EPUBParser.openCached(url: destURL)
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                throw error
            }
            let rawTitle = doc.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (rawTitle?.isEmpty == false) ? rawTitle! : securityScopedURL.deletingPathExtension().lastPathComponent
            let size = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let item = LibrarySyncPlanner.sanitizeBook(MangaItem(
                id: bookId,
                title: title,
                seriesName: MangaItem.inferSeriesName(from: title),
                volumeNumber: MangaItem.inferVolumeNumber(from: title),
                author: doc.metadata.author,
                source: .local,
                localFileName: destFileName,
                fileExtension: ext,
                fileSizeBytes: size,
                currentPage: 0,
                totalPages: doc.pageCount,
                preferredDirection: doc.metadata.pageProgressionDirection
            ))
            return ImportedEPUB(item: item, derived: BookDerived(book: item), sizeBytes: size)
        }.value

        let item = imported.item
        downloadManager.registerLocalFile(named: item.localFileName ?? "", bookId: item.id, sizeBytes: imported.sizeBytes)
        catalog.insert([(item, imported.derived)], atFront: true)
        readingState.seed([item])
        writer?.upsertBook(item)
        pruneSampleBooksIfRealLibraryExists()
        return item
    }

    // MARK: - Jellyfin Sync (background parse / merge)

    public func syncBooksFromJellyfin() async {
        guard jellyfinClient.isConnected, !catalog.isSyncingJellyfin else { return }
        catalog.isSyncingJellyfin = true
        defer { catalog.isSyncingJellyfin = false }

        do {
            let remoteItems = try await jellyfinClient.fetchItems(recursive: true, onlyBooks: true)
            if !catalog.isLoaded { await waitUntilLoaded() }
            let existing = catalog.peekAll()
            let serverURL = jellyfinClient.session?.serverURL
            let plan = await Task.detached(priority: .utility) {
                LibrarySyncPlanner.plan(existing: existing, remote: remoteItems, serverURL: serverURL)
            }.value

            // Apply catalog-only patches to the *live* items (reading progress made meanwhile is preserved).
            var impact: CatalogStore.ChangeImpact = .none
            var changed: [MangaItem] = []
            changed.reserveCapacity(plan.updates.count + plan.insertions.count)
            for update in plan.updates {
                guard let result = catalog.update(id: update.patch.bookId, derived: update.derived, { update.patch.apply(to: &$0) }),
                      result.impact != .none else { continue }
                impact = max(impact, result.impact)
                changed.append(result.book)
                readingState.existingState(for: result.book.id)?.apply(result.book)
            }
            catalog.publish(impact)
            if !plan.insertions.isEmpty {
                catalog.insert(plan.insertions.map { ($0.book, Optional($0.derived)) }, atFront: false)
                readingState.seed(plan.insertions.map(\.book))
                changed.append(contentsOf: plan.insertions.map(\.book))
            }
            readingState.rebuildContinueReading(from: catalog.peekAll())
            pruneSampleBooksIfRealLibraryExists()
            writer?.upsertBooks(changed)
            catalog.lastSyncFailed = false
            catalog.lastSyncMessage = ShioriL10n.text("\(plan.remoteCount) 冊を同期しました")
        } catch {
            catalog.lastSyncFailed = true
            catalog.lastSyncMessage = ShioriL10n.text("同期エラー: \(error.localizedDescription)")
        }
    }

    // MARK: - Downloads

    public func downloadBook(_ item: MangaItem) {
        let requestedQuality = settingsStore.settings.downloadQuality
        downloadManager.startDownload(
            item: item,
            jellyfinClient: jellyfinClient,
            quality: requestedQuality
        ) { [weak self] result in
            guard let self else { return }
            if case .success(let localURL) = result {
                Task { @MainActor in
                    await self.finalizeDownloadedBook(
                        bookId: item.id,
                        localURL: localURL,
                        appliedQuality: requestedQuality
                    )
                }
            }
        }
    }

    /// Removes the local EPUB copy and clears its DB optimization flag so a future re-download starts fresh.
    public func deleteDownloadedFile(for item: MangaItem) {
        downloadManager.deleteDownloadedFile(for: item)
        if let result = catalog.update(id: item.id, { book in
            book.optimizedQuality = nil
            if book.source == .jellyfin {
                book.localFileName = nil
            }
        }) {
            catalog.publish(result.impact)
            writer?.upsertBook(result.book)
        }
    }

    /// Number of locally downloaded books that have not yet been optimized to at least `target`.
    public func optimizableBookCount(for target: DownloadQuality) -> Int {
        guard target != .original else { return 0 }
        return catalog.books.reduce(into: 0) { count, book in
            if downloadManager.hasLocalFile(book), book.needsOptimization(for: target) {
                count += 1
            }
        }
    }

    /// Number of locally downloaded books that have never been optimized (`optimizedQuality == nil`).
    public var unoptimizedDownloadedBookCount: Int {
        catalog.books.reduce(into: 0) { count, book in
            if downloadManager.hasLocalFile(book), !book.isOptimized {
                count += 1
            }
        }
    }

    public func cancelDownloadOptimization() {
        optimizationTask?.cancel()
    }

    /// Optimizes already-downloaded EPUB files in-place using `EPUBCompressor`, skipping any book whose
    /// persisted DB flag (`optimizedQuality`) is already at or above `quality`.
    @discardableResult
    public func optimizeDownloadedBooks(
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile? = nil
    ) async -> BatchOptimizationSummary {
        guard quality != .original else {
            return BatchOptimizationSummary(optimizedCount: 0, skippedCount: 0, savedBytes: 0, wasCancelled: false)
        }
        if let existing = optimizationTask {
            return await existing.value
        }

        let resolvedProfile = displayProfile ?? DeviceDisplayProfile.current()
        let allDownloaded = catalog.peekAll().filter { downloadManager.hasLocalFile($0) }
        let targets = allDownloaded.filter { $0.needsOptimization(for: quality) }
        let skipped = allDownloaded.count - targets.count

        guard !targets.isEmpty else {
            return BatchOptimizationSummary(optimizedCount: 0, skippedCount: skipped, savedBytes: 0, wasCancelled: false)
        }

        var initialItems: [BookOptimizationItem] = []
        initialItems.reserveCapacity(targets.count)
        for book in targets {
            let bytes: Int64
            if let known = book.fileSizeBytes, known > 0 {
                bytes = known
            } else if let url = downloadManager.localURL(for: book),
                      let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                bytes = Int64(sz)
            } else {
                bytes = 0
            }
            initialItems.append(BookOptimizationItem(id: book.id, title: book.displayTitle, originalBytes: bytes))
        }

        isOptimizingDownloads = true
        activeOptimizationQuality = quality
        optimizationCompletedCount = 0
        optimizationTotalCount = targets.count
        optimizationItems = initialItems
        optimizationTotalOriginalBytes = 0
        optimizationTotalSavedBytes = 0

        let task = Task<BatchOptimizationSummary, Never> { @MainActor in
            defer {
                self.isOptimizingDownloads = false
                self.optimizationTask = nil
                self.downloadManager.refreshLocalFileIndex()
            }

            var optimizedCount = 0
            var totalSavedBytes: Int64 = 0
            var cancelled = false

            for (index, book) in targets.enumerated() {
                if Task.isCancelled {
                    cancelled = true
                    break
                }
                guard let localURL = self.downloadManager.localURL(for: book) else {
                    self.optimizationItems[index].status = .failed
                    self.optimizationCompletedCount += 1
                    continue
                }

                self.optimizationItems[index].status = .processing(progress: 0.0)
                let throttle = ProgressEmitGate()

                let outcome: (originalBytes: Int64, newSize: Int64, saved: Int64, replaced: Bool)? = await Task.detached(priority: .utility) {
                    let fm = FileManager.default
                    let tempOut = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-opt.epub")
                    defer { try? fm.removeItem(at: tempOut) }
                    do {
                        let res = try EPUBCompressor.compress(
                            inputURL: localURL,
                            outputURL: tempOut,
                            quality: quality,
                            displayProfile: resolvedProfile,
                            onProgress: { [weak self] p in
                                guard throttle.shouldEmit(progress: p) else { return }
                                Task { @MainActor [weak self] in
                                    guard let self, index < self.optimizationItems.count else { return }
                                    if case .processing = self.optimizationItems[index].status {
                                        self.optimizationItems[index].status = .processing(progress: p)
                                    }
                                }
                            }
                        )
                        if res.compressedBytes > 0 && res.compressedBytes < res.originalBytes {
                            _ = try fm.replaceItemAt(localURL, withItemAt: tempOut)
                            return (res.originalBytes, res.compressedBytes, res.originalBytes - res.compressedBytes, true)
                        } else {
                            return (res.originalBytes, res.originalBytes, 0, false)
                        }
                    } catch is CancellationError {
                        return nil
                    } catch {
                        return nil
                    }
                }.value

                if Task.isCancelled {
                    cancelled = true
                    break
                }

                if let outcome {
                    if outcome.replaced {
                        EPUBParser.evictCachedDocument(for: localURL)
                        self.optimizationItems[index].status = .completed(
                            originalBytes: outcome.originalBytes,
                            optimizedBytes: outcome.newSize
                        )
                    } else {
                        self.optimizationItems[index].status = .unchanged(bytes: outcome.originalBytes)
                    }
                    self.optimizationTotalOriginalBytes += outcome.originalBytes
                    self.optimizationTotalSavedBytes += outcome.saved
                    totalSavedBytes += outcome.saved
                    optimizedCount += 1
                    if let updated = self.catalog.update(id: book.id, { item in
                        item.fileSizeBytes = outcome.newSize
                        item.optimizedQuality = quality
                    }) {
                        self.catalog.publish(updated.impact)
                        self.writer?.upsertBook(updated.book)
                    }
                } else {
                    self.optimizationItems[index].status = .failed
                }
                self.optimizationCompletedCount += 1
            }

            return BatchOptimizationSummary(
                optimizedCount: optimizedCount,
                skippedCount: skipped,
                savedBytes: totalSavedBytes,
                wasCancelled: cancelled
            )
        }

        optimizationTask = task
        return await task.value
    }

    private func finalizeDownloadedBook(
        bookId: String,
        localURL: URL,
        appliedQuality: DownloadQuality
    ) async {
        let info = await Task.detached(priority: .utility) { () -> (size: Int64?, pageCount: Int, direction: ReadingDirection?)? in
            let size = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            // Cached open: the reader usually opens this book right after downloading.
            guard let doc = try? EPUBParser.openCached(url: localURL) else {
                return (size, 0, nil)
            }
            return (size, doc.pageCount, doc.metadata.pageProgressionDirection)
        }.value

        guard let result = catalog.update(id: bookId, { book in
            book.localFileName = localURL.lastPathComponent
            if let size = info?.size { book.fileSizeBytes = size }
            if let count = info?.pageCount, count > 0 { book.totalPages = count }
            if book.preferredDirection == nil, let dir = info?.direction { book.preferredDirection = dir }
            book.optimizedQuality = appliedQuality == .original ? nil : appliedQuality
        }) else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)
    }

    // MARK: - Reading Progress

    public func updateReadingProgress(
        bookId: String,
        currentPage: Int,
        totalPages: Int,
        recordHistory: Bool = true
    ) {
        let clampedPage = max(0, min(currentPage, max(0, totalPages - 1)))
        let completed = totalPages > 0 && clampedPage >= totalPages - 1
        let now = Date()
        guard let result = catalog.update(id: bookId, { book in
            book.currentPage = clampedPage
            if totalPages > 0 { book.totalPages = totalPages }
            book.isCompleted = completed
            book.lastReadDate = now
        }) else { return }
        let updated = result.book

        // Page turns inside the active book are silent; a status flip, or switching to another book
        // (series "latest activity" ordering), refreshes derived groupings once.
        var impact = result.impact
        if lastActiveBookId != bookId {
            lastActiveBookId = bookId
            impact = max(impact, .derived)
        }
        catalog.publish(impact)

        readingState.state(for: updated).apply(updated)
        readingState.noteReadingActivity(bookId: bookId, isCompleted: completed, hasLastRead: true)

        var entry: ReadingHistoryEntry?
        if recordHistory {
            let created = ReadingHistoryEntry(
                bookId: bookId,
                bookTitle: updated.title,
                pageIndex: clampedPage,
                totalPages: totalPages,
                readAt: now
            )
            readingState.recordHistory(created)
            entry = created
        }

        writer?.enqueue { batch in
            batch.upsertBook(updated)
            if let entry { batch.upsertHistory(entry) }
        }

        if let jfId = updated.jellyfinItemId {
            jellyfinClient.scheduleReadingProgressSync(
                itemId: jfId,
                currentPage: clampedPage,
                totalPages: totalPages,
                isCompleted: completed
            )
        }
    }

    public func updatePerBookReaderOptions(
        bookId: String,
        direction: ReadingDirection?,
        singleCover: Bool?,
        spreadShift: Bool?
    ) {
        mutateReaderOptions(bookId: bookId) { book in
            book.preferredDirection = direction
            book.singleCoverOverride = singleCover
            book.spreadShiftOverride = spreadShift
        }
    }

    /// Extended per-book reader options. `nil` means "follow the global setting".
    public func updatePerBookReaderOptions(
        bookId: String,
        direction: ReadingDirection?,
        singleCover: Bool?,
        spreadShift: Bool?,
        spreadMode: SpreadMode?,
        verticalMode: Bool?,
        marginCrop: Bool?
    ) {
        mutateReaderOptions(bookId: bookId) { book in
            book.preferredDirection = direction
            book.singleCoverOverride = singleCover
            book.spreadShiftOverride = spreadShift
            book.preferredSpreadMode = spreadMode
            book.preferredVerticalMode = verticalMode
            book.preferredMarginCrop = marginCrop
        }
    }

    private func mutateReaderOptions(bookId: String, _ mutate: (inout MangaItem) -> Void) {
        guard let result = catalog.update(id: bookId, mutate), result.impact != .none else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)
    }

    public func toggleFavorite(bookId: String) {
        guard let result = catalog.update(id: bookId, { $0.isFavorite.toggle() }) else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)

        if let jfId = result.book.jellyfinItemId, jellyfinClient.isConnected {
            let newFavorite = result.book.isFavorite
            Task {
                await jellyfinClient.syncFavorite(itemId: jfId, isFavorite: newFavorite)
            }
        }
    }

    // MARK: - Deletion

    public func deleteBook(_ item: MangaItem) {
        removeBooks([catalog.peek(id: item.id) ?? item])
    }

    private func removeBooks(_ items: [MangaItem]) {
        guard !items.isEmpty else { return }
        let ids = Set(items.map(\.id))
        for item in items {
            downloadManager.deleteDownloadedFile(for: item)
        }
        catalog.remove(ids: ids)
        readingState.remove(bookIds: ids)
        if let lastActiveBookId, ids.contains(lastActiveBookId) { self.lastActiveBookId = nil }
        writer?.enqueue { batch in
            for id in ids {
                batch.deleteBook(id: id)
                batch.deleteBookmarks(forBookId: id)
                batch.deleteHistory(forBookId: id)
            }
        }
    }

    // MARK: - Bookmarks

    public func upsertBookmark(
        book: MangaItem,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String?,
        note: String,
        ribbonColor: BookmarkRibbonColor
    ) {
        let mark: ShioriBookmark
        if var existing = readingState.bookmark(forBookId: book.id, pageIndex: pageIndex) {
            existing.note = note
            existing.ribbonColor = ribbonColor
            existing.chapterTitle = chapterTitle
            existing.updatedAt = Date()
            mark = existing
        } else {
            mark = ShioriBookmark(
                bookId: book.id,
                bookTitle: book.title,
                pageIndex: pageIndex,
                totalPages: totalPages,
                chapterTitle: chapterTitle,
                note: note,
                ribbonColor: ribbonColor
            )
        }
        readingState.upsertBookmark(mark)
        writer?.enqueue { $0.upsertBookmark(mark) }
    }

    public func removeBookmark(id: String) {
        readingState.removeBookmark(id: id)
        writer?.enqueue { $0.deleteBookmark(id: id) }
    }

    // MARK: - Shelves

    public func addShelf(name: String, iconName: String = "books.vertical.fill", appearanceOverride: ShelfAppearance? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        catalog.shelves.append(CustomShelf(name: trimmed, iconName: iconName, appearanceOverride: appearanceOverride))
        let shelves = catalog.shelves
        writer?.enqueue { $0.replaceShelves(shelves) }
    }

    public func deleteShelf(id: String) {
        catalog.shelves.removeAll { $0.id == id }
        var changed: [MangaItem] = []
        var impact: CatalogStore.ChangeImpact = .none
        for book in catalog.peekAll() where book.shelfIds.contains(id) {
            if let result = catalog.update(id: book.id, { $0.shelfIds.removeAll { $0 == id } }) {
                impact = max(impact, result.impact)
                changed.append(result.book)
            }
        }
        catalog.publish(impact)
        let shelves = catalog.shelves
        writer?.enqueue { batch in
            batch.replaceShelves(shelves)
            changed.forEach { batch.upsertBook($0) }
        }
    }

    public func toggleBook(_ bookId: String, inShelf shelfId: String) {
        guard let result = catalog.update(id: bookId, { book in
            if book.shelfIds.contains(shelfId) {
                book.shelfIds.removeAll { $0 == shelfId }
            } else {
                book.shelfIds.append(shelfId)
            }
        }) else { return }
        catalog.publish(result.impact)
        writer?.upsertBook(result.book)
    }

    // MARK: - Filtering / Grouping (regex-free; uses pre-computed `BookDerived`)

    public func filteredBooks(
        shelfId: String?,
        filter: ShelfFilter,
        searchText: String,
        sortOrder: ShelfSortOrder
    ) -> [MangaItem] {
        var result = catalog.books

        if let shelfId {
            result = result.filter { $0.shelfIds.contains(shelfId) }
        }

        switch filter {
        case .all: break
        case .unread: result = result.filter(\.isUnread)
        case .reading: result = result.filter(\.isReading)
        case .completed: result = result.filter(\.isCompleted)
        case .favorites: result = result.filter(\.isFavorite)
        case .downloaded: result = result.filter { downloadManager.hasLocalFile($0) }
        }

        let derived = catalog.derivedById
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            result = result.filter { book in
                (derived[book.id] ?? BookDerived(book: book)).searchText.contains(query)
            }
        }

        switch sortOrder {
        case .recentlyRead:
            result.sort { ($0.lastReadDate ?? $0.dateAdded) > ($1.lastReadDate ?? $1.dateAdded) }
        case .titleAscending:
            result = CatalogComputation.sortedByTitle(result, derived: derived, ascending: true)
        case .titleDescending:
            result = CatalogComputation.sortedByTitle(result, derived: derived, ascending: false)
        case .dateAddedNewest:
            result.sort { $0.dateAdded > $1.dateAdded }
        case .authorAscending:
            result = CatalogComputation.sortedByAuthor(result, derived: derived)
        case .yearNewest:
            result.sort { ($0.publicationYear ?? 0) > ($1.publicationYear ?? 0) }
        case .yearOldest:
            result.sort { ($0.publicationYear ?? 9999) < ($1.publicationYear ?? 9999) }
        }
        return result
    }

    /// Derived-key map for arbitrary items: catalog entries are reused only when their catalog fields match.
    private func derivedMap(for items: [MangaItem]) -> [String: BookDerived] {
        var map: [String: BookDerived] = [:]
        map.reserveCapacity(items.count)
        for item in items {
            map[item.id] = catalog.derived(for: item)
        }
        return map
    }

    /// Groups books by Series, Author, Genre, or Publication Year for Apple Books-style categorized shelves.
    public func groupBooks(_ items: [MangaItem], by grouping: ShelfGrouping) -> [MangaSeriesGroup] {
        let derived = derivedMap(for: items)
        switch grouping {
        case .series:
            return CatalogComputation.seriesGroups(from: items, derived: derived)
        case .author:
            return CatalogComputation.authorGroups(from: items, derived: derived, unknownAuthor: ShioriL10n.text("作者不明"))
        case .genre:
            return CatalogComputation.genreGroups(from: items, derived: derived, otherGenre: ShioriL10n.text("その他"))
        case .year:
            return CatalogComputation.yearGroups(
                from: items,
                derived: derived,
                unknownYear: ShioriL10n.text("発行年不明"),
                yearLabel: { ShioriL10n.text("\($0)年") }
            )
        case .none:
            return items.map { MangaSeriesGroup(id: $0.id, name: derived[$0.id]?.displayTitle ?? $0.displayTitle, books: [$0]) }
        }
    }

    public func groupIntoSeries(_ items: [MangaItem]) -> [MangaSeriesGroup] {
        CatalogComputation.seriesGroups(from: items, derived: derivedMap(for: items))
    }
}

/// Lock-protected throttle for per-book page compression progress callbacks.
private final class ProgressEmitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTime: CFAbsoluteTime = 0
    private var lastProgress: Double = -1

    func shouldEmit(progress: Double) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        defer { lock.unlock() }
        if progress >= 1.0 || lastProgress < 0 {
            lastTime = now
            lastProgress = progress
            return true
        }
        guard (now - lastTime) >= 0.08 && abs(progress - lastProgress) >= 0.02 else {
            return false
        }
        lastTime = now
        lastProgress = progress
        return true
    }
}
