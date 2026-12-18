import Foundation
import Observation

/// Live, per-book reading state — the single source of truth for progress and per-book reader options.
///
/// A view that reads `state.currentPage` is invalidated only when *this* book's state changes.
/// Catalog snapshots (`MangaSeriesGroup.books`) may carry stale copies of these values; always prefer this object
/// (or `LibraryStore.book(id:)`, which returns the live item) for progress UI and reader resume position.
@Observable
@MainActor
public final class BookReadingState: Identifiable {
    public let id: String
    public internal(set) var currentPage: Int
    public internal(set) var totalPages: Int
    public internal(set) var lastReadDate: Date?
    public internal(set) var isCompleted: Bool
    public internal(set) var isFavorite: Bool
    public internal(set) var preferredDirection: ReadingDirection?
    public internal(set) var singleCoverOverride: Bool?
    public internal(set) var spreadShiftOverride: Bool?
    public internal(set) var preferredSpreadMode: SpreadMode?
    public internal(set) var preferredVerticalMode: Bool?
    public internal(set) var preferredMarginCrop: Bool?
    /// Ribbon color of the lowest-page bookmark of this book (`nil` = no bookmarks). Use for cover ribbons.
    public internal(set) var bookmarkColor: BookmarkRibbonColor?

    public init(book: MangaItem) {
        self.id = book.id
        self.currentPage = book.currentPage
        self.totalPages = book.totalPages
        self.lastReadDate = book.lastReadDate
        self.isCompleted = book.isCompleted
        self.isFavorite = book.isFavorite
        self.preferredDirection = book.preferredDirection
        self.singleCoverOverride = book.singleCoverOverride
        self.spreadShiftOverride = book.spreadShiftOverride
        self.preferredSpreadMode = book.preferredSpreadMode
        self.preferredVerticalMode = book.preferredVerticalMode
        self.preferredMarginCrop = book.preferredMarginCrop
        self.bookmarkColor = nil
    }

    public var bookId: String { id }

    public var progress: Double {
        guard totalPages > 0 else { return isCompleted ? 1.0 : 0.0 }
        if isCompleted { return 1.0 }
        return min(max(Double(currentPage + 1) / Double(totalPages), 0.0), 1.0)
    }

    public var isUnread: Bool { currentPage == 0 && !isCompleted && lastReadDate == nil }
    public var isReading: Bool { !isUnread && !isCompleted }

    /// Copies reading-state fields from `book`, assigning only values that actually changed.
    func apply(_ book: MangaItem) {
        if currentPage != book.currentPage { currentPage = book.currentPage }
        if totalPages != book.totalPages { totalPages = book.totalPages }
        if lastReadDate != book.lastReadDate { lastReadDate = book.lastReadDate }
        if isCompleted != book.isCompleted { isCompleted = book.isCompleted }
        if isFavorite != book.isFavorite { isFavorite = book.isFavorite }
        if preferredDirection != book.preferredDirection { preferredDirection = book.preferredDirection }
        if singleCoverOverride != book.singleCoverOverride { singleCoverOverride = book.singleCoverOverride }
        if spreadShiftOverride != book.spreadShiftOverride { spreadShiftOverride = book.spreadShiftOverride }
        if preferredSpreadMode != book.preferredSpreadMode { preferredSpreadMode = book.preferredSpreadMode }
        if preferredVerticalMode != book.preferredVerticalMode { preferredVerticalMode = book.preferredVerticalMode }
        if preferredMarginCrop != book.preferredMarginCrop { preferredMarginCrop = book.preferredMarginCrop }
    }

    /// Writes this state's reading fields into `book`.
    public func merge(into book: inout MangaItem) {
        book.currentPage = currentPage
        book.totalPages = totalPages
        book.lastReadDate = lastReadDate
        book.isCompleted = isCompleted
        book.isFavorite = isFavorite
        book.preferredDirection = preferredDirection
        book.singleCoverOverride = singleCoverOverride
        book.spreadShiftOverride = spreadShiftOverride
        book.preferredSpreadMode = preferredSpreadMode
        book.preferredVerticalMode = preferredVerticalMode
        book.preferredMarginCrop = preferredMarginCrop
    }
}

/// Reading progress, per-book reader options, history and bookmarks.
@Observable
@MainActor
public final class ReadingStateStore {
    public static let historyLimit = 100

    /// Most recent first, at most `historyLimit` entries (one per book).
    public private(set) var history: [ReadingHistoryEntry] = []
    /// All bookmarks, most recently created/updated first.
    public private(set) var bookmarks: [ShioriBookmark] = []
    /// Bookmarks grouped per book, sorted by `pageIndex`.
    public private(set) var bookmarksByBookId: [String: [ShioriBookmark]] = [:]
    /// IDs of started-but-unfinished books, most recently read first.
    public private(set) var continueReadingBookIds: [String] = []

    @ObservationIgnored private var states: [String: BookReadingState] = [:]
    @ObservationIgnored private var bookmarkPageLookup: [String: [Int: ShioriBookmark]] = [:]
    /// Resolves IDs to live `MangaItem`s for `continueReadingBooks`.
    @ObservationIgnored weak var catalog: CatalogStore?

    public init() {}

    // MARK: Per-book State

    /// Live state for a book. Returns a detached placeholder (not registered) for unknown IDs.
    public func state(for bookId: String) -> BookReadingState {
        if let existing = states[bookId] { return existing }
        if let book = catalog?.peek(id: bookId) {
            return register(book)
        }
        return BookReadingState(book: MangaItem(id: bookId, title: ""))
    }

    /// Live state for a book, seeding it from `book` when it does not exist yet.
    public func state(for book: MangaItem) -> BookReadingState {
        states[book.id] ?? register(book)
    }

    public func existingState(for bookId: String) -> BookReadingState? {
        states[bookId]
    }

    @discardableResult
    func register(_ book: MangaItem) -> BookReadingState {
        if let existing = states[book.id] {
            existing.apply(book)
            return existing
        }
        let created = BookReadingState(book: book)
        created.bookmarkColor = bookmarksByBookId[book.id]?.first?.ribbonColor
        states[book.id] = created
        return created
    }

    // MARK: Loading

    func load(books: [MangaItem], bookmarks: [ShioriBookmark], history: [ReadingHistoryEntry]) {
        var newStates: [String: BookReadingState] = [:]
        newStates.reserveCapacity(books.count)
        for book in books {
            if let existing = states[book.id] {
                existing.apply(book)
                newStates[book.id] = existing
            } else {
                newStates[book.id] = BookReadingState(book: book)
            }
        }
        states = newStates
        self.history = Array(history.prefix(Self.historyLimit))
        replaceBookmarks(bookmarks)
        rebuildContinueReading(from: books)
    }

    func seed(_ books: [MangaItem]) {
        for book in books { register(book) }
    }

    func remove(bookIds: Set<String>) {
        guard !bookIds.isEmpty else { return }
        for id in bookIds { states.removeValue(forKey: id) }
        if history.contains(where: { bookIds.contains($0.bookId) }) {
            history.removeAll { bookIds.contains($0.bookId) }
        }
        if bookmarks.contains(where: { bookIds.contains($0.bookId) }) {
            replaceBookmarks(bookmarks.filter { !bookIds.contains($0.bookId) })
        }
        if continueReadingBookIds.contains(where: bookIds.contains) {
            continueReadingBookIds.removeAll { bookIds.contains($0) }
        }
    }

    // MARK: Continue Reading

    public var continueReadingBooks: [MangaItem] {
        guard let catalog else { return [] }
        return continueReadingBookIds.compactMap { catalog.book(id: $0) }
    }

    func rebuildContinueReading(from books: [MangaItem]) {
        let ids = books
            .filter { $0.lastReadDate != nil && !$0.isCompleted }
            .sorted { ($0.lastReadDate ?? .distantPast) > ($1.lastReadDate ?? .distantPast) }
            .map(\.id)
        if ids != continueReadingBookIds { continueReadingBookIds = ids }
    }

    func noteReadingActivity(bookId: String, isCompleted: Bool, hasLastRead: Bool) {
        if isCompleted || !hasLastRead {
            if continueReadingBookIds.contains(bookId) {
                continueReadingBookIds.removeAll { $0 == bookId }
            }
        } else if continueReadingBookIds.first != bookId {
            var ids = continueReadingBookIds
            ids.removeAll { $0 == bookId }
            ids.insert(bookId, at: 0)
            continueReadingBookIds = ids
        }
    }

    // MARK: History

    func recordHistory(_ entry: ReadingHistoryEntry) {
        var updated = history
        updated.removeAll { $0.bookId == entry.bookId }
        updated.insert(entry, at: 0)
        if updated.count > Self.historyLimit {
            updated.removeLast(updated.count - Self.historyLimit)
        }
        history = updated
    }

    // MARK: Bookmarks

    /// Bookmarks of one book sorted by page (O(1) dictionary lookup).
    public func bookmarks(forBookId bookId: String) -> [ShioriBookmark] {
        bookmarksByBookId[bookId] ?? []
    }

    /// O(1) lookup of the bookmark on a specific page.
    public func bookmark(forBookId bookId: String, pageIndex: Int) -> ShioriBookmark? {
        _ = bookmarksByBookId[bookId]
        return bookmarkPageLookup[bookId]?[pageIndex]
    }

    func replaceBookmarks(_ marks: [ShioriBookmark]) {
        bookmarks = marks
        var grouped: [String: [ShioriBookmark]] = [:]
        for mark in marks { grouped[mark.bookId, default: []].append(mark) }
        var lookup: [String: [Int: ShioriBookmark]] = [:]
        for (bookId, list) in grouped {
            let sorted = list.sorted { $0.pageIndex < $1.pageIndex }
            grouped[bookId] = sorted
            var pages: [Int: ShioriBookmark] = [:]
            for mark in sorted where pages[mark.pageIndex] == nil { pages[mark.pageIndex] = mark }
            lookup[bookId] = pages
        }
        let affected = Set(bookmarksByBookId.keys).union(grouped.keys)
        bookmarksByBookId = grouped
        bookmarkPageLookup = lookup
        for bookId in affected { refreshBookmarkColor(bookId: bookId) }
    }

    /// Inserts or replaces (by `id`) a bookmark.
    func upsertBookmark(_ mark: ShioriBookmark) {
        var all = bookmarks
        if let idx = all.firstIndex(where: { $0.id == mark.id }) {
            all[idx] = mark
        } else {
            all.insert(mark, at: 0)
        }
        bookmarks = all
        rebuildBookmarkIndex(bookId: mark.bookId)
    }

    @discardableResult
    func removeBookmark(id: String) -> ShioriBookmark? {
        guard let idx = bookmarks.firstIndex(where: { $0.id == id }) else { return nil }
        var all = bookmarks
        let removed = all.remove(at: idx)
        bookmarks = all
        rebuildBookmarkIndex(bookId: removed.bookId)
        return removed
    }

    private func rebuildBookmarkIndex(bookId: String) {
        let sorted = bookmarks.filter { $0.bookId == bookId }.sorted { $0.pageIndex < $1.pageIndex }
        if sorted.isEmpty {
            bookmarksByBookId.removeValue(forKey: bookId)
            bookmarkPageLookup.removeValue(forKey: bookId)
        } else {
            bookmarksByBookId[bookId] = sorted
            var pages: [Int: ShioriBookmark] = [:]
            for mark in sorted where pages[mark.pageIndex] == nil { pages[mark.pageIndex] = mark }
            bookmarkPageLookup[bookId] = pages
        }
        refreshBookmarkColor(bookId: bookId)
    }

    private func refreshBookmarkColor(bookId: String) {
        guard let state = states[bookId] else { return }
        let color = bookmarksByBookId[bookId]?.first?.ribbonColor
        if state.bookmarkColor != color { state.bookmarkColor = color }
    }
}
