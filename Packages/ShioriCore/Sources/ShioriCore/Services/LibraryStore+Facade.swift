import Foundation

/// Forwards to the sub-stores so call sites can migrate incrementally.
extension LibraryStore {
    // MARK: - Facade (back-compat forwarding)

    /// All books (live). Setting replaces the whole catalog and rebuilds derived caches **synchronously**
    /// (intended for tests / bulk replacement; it does not persist — call `saveState()` if needed).
    public var books: [MangaItem] {
        get { catalog.books }
        set {
            catalog.replaceAll(newValue, rebuildSynchronously: true)
            readingState.replaceBooks(newValue)
        }
    }

    public var bookmarks: [ShioriBookmark] {
        readingState.bookmarks
    }

    public var history: [ReadingHistoryEntry] {
        readingState.history
    }

    public var shelves: [CustomShelf] {
        catalog.shelves
    }

    public var settings: ReaderSettings {
        get { settingsStore.settings }
        set { settingsStore.settings = newValue }
    }

    public var isSyncingJellyfin: Bool {
        catalog.isSyncingJellyfin
    }

    public var lastSyncMessage: String? {
        catalog.lastSyncMessage
    }

    public var lastSyncFailed: Bool {
        catalog.lastSyncFailed
    }

    /// `false` until persisted books have been loaded at launch (avoid treating an empty list as "no library").
    public var isLoaded: Bool {
        catalog.isLoaded
    }

    public var allSeriesGroups: [MangaSeriesGroup] {
        catalog.allSeriesGroups
    }

    public var allAuthorGroups: [MangaSeriesGroup] {
        catalog.allAuthorGroups
    }

    public var discoverAuthorGroups: [MangaSeriesGroup] {
        catalog.discoverAuthorGroups
    }

    public var discoverTitleGroups: [MangaSeriesGroup] {
        catalog.discoverTitleGroups
    }

    public var seriesIndex: [String: [String]] {
        catalog.seriesIndex
    }

    public var authorIndex: [String: [String]] {
        catalog.authorIndex
    }

    public var bookmarksByBookId: [String: [ShioriBookmark]] {
        readingState.bookmarksByBookId
    }

    public var booksById: [String: MangaItem] {
        catalog.booksById
    }

    public func recentlyAddedSeries(limit: Int = 12) -> [MangaSeriesGroup] {
        catalog.recentlyAddedSeries(limit: limit)
    }

    public func recommendedSeries(limit: Int = 12) -> [MangaSeriesGroup] {
        catalog.recommendedSeries(limit: limit)
    }

    public func randomSeries(seed: UInt64, limit: Int = 12) -> [MangaSeriesGroup] {
        catalog.randomSeries(
            seed: seed,
            limit: limit,
        )
    }

    public func seriesBooks(named name: String) -> [MangaItem] {
        catalog.seriesBooks(named: name)
    }

    public func authorBooks(named name: String) -> [MangaItem] {
        catalog.authorBooks(named: name)
    }

    /// O(1) live lookup (always current reading progress). Use before opening the reader from any cached group.
    public func book(id: String) -> MangaItem? {
        catalog.book(id: id)
    }

    /// Live copy of `book` (or `book` itself if it was removed).
    public func live(_ item: MangaItem) -> MangaItem {
        catalog.live(item)
    }

    public func readingState(for bookId: String) -> BookReadingState {
        readingState.state(for: bookId)
    }

    public var continueReadingBooks: [MangaItem] {
        readingState.continueReadingBooks
    }

    /// Bookmarks of a book sorted by page (O(1)).
    public func bookmarks(for bookId: String) -> [ShioriBookmark] {
        readingState.bookmarks(forBookId: bookId)
    }

    /// O(1) bookmark lookup for a page.
    public func bookmark(for bookId: String, pageIndex: Int) -> ShioriBookmark? {
        readingState.bookmark(forBookId: bookId, pageIndex: pageIndex)
    }

    public func bookmark(forBookId bookId: String, pageIndex: Int) -> ShioriBookmark? {
        readingState.bookmark(forBookId: bookId, pageIndex: pageIndex)
    }

    /// Synchronously recomputes derived groupings (tests / maintenance only).
    public func rebuildDerivedCachesNow() {
        catalog.rebuildDerivedCachesNow()
    }

    public func waitForDerivedCaches() async {
        await catalog.waitForDerivedCaches()
    }
}
