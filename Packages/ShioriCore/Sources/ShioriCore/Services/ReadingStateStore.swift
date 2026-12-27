import Foundation
import Observation

/// Reading progress, per-book reader options, history and bookmarks.
@Observable
@MainActor
public final class ReadingStateStore {
    public static let historyLimit = 100

    /// Most recent first, at most `historyLimit` entries (one per book).
    public private(set) var history: [ReadingHistoryEntry] = []
    /// All bookmarks, most recently created/updated first.
    public private(set) var bookmarks: [ShioriBookmark] = []
    /// Bookmarks grouped per book, sorted by `pageIndex`, then `chapterProgress`.
    public private(set) var bookmarksByBookId: [String: [ShioriBookmark]] = [:]
    /// IDs of started-but-unfinished books, most recently read first.
    public private(set) var continueReadingBookIds: [String] = []

    @ObservationIgnored private var states: [String: BookReadingState] = [:]
    @ObservationIgnored private var bookmarkPageLookup: [String: [Int: ShioriBookmark]] = [:]
    /// Everything stored, including entries of other accounts' books, which are never published. Same order as
    /// `bookmarks` / `history`.
    @ObservationIgnored private(set) var allPersistedBookmarks: [ShioriBookmark] = []
    @ObservationIgnored private(set) var allPersistedHistory: [ReadingHistoryEntry] = []
    /// Resolves IDs to live `MangaItem`s for `continueReadingBooks`.
    @ObservationIgnored weak var catalog: CatalogStore?

    public init() {}

    // MARK: Per-book State

    /// Live state for a book. Returns a detached placeholder (not registered) for unknown IDs.
    public func state(for bookId: String) -> BookReadingState {
        if let existing = states[bookId] {
            return existing
        }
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

    /// Publishes the parts of `bookmarks` / `history` that belong to `visibleBookIds` and keeps the rest aside.
    /// The history limit applies to the visible entries only, so another account's reading never displaces them.
    func load(
        books: [MangaItem],
        bookmarks: [ShioriBookmark],
        history: [ReadingHistoryEntry],
        visibleBookIds: Set<String>,
    ) {
        allPersistedBookmarks = bookmarks
        allPersistedHistory = history
        self.history = Array(history.lazy.filter { visibleBookIds.contains($0.bookId) }.prefix(Self.historyLimit))
        replaceBookmarks(bookmarks.filter { visibleBookIds.contains($0.bookId) })
        replaceBooks(books)
    }

    /// Replaces the per-book states, keeping the objects of books that stay.
    func replaceBooks(_ books: [MangaItem]) {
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
        for book in books {
            refreshBookmarkColor(bookId: book.id)
        }
        rebuildContinueReading(from: books)
    }

    func seed(_ books: [MangaItem]) {
        for book in books {
            register(book)
        }
    }

    func remove(bookIds: Set<String>) {
        guard !bookIds.isEmpty else { return }
        for id in bookIds {
            states.removeValue(forKey: id)
        }
        allPersistedHistory.removeAll { bookIds.contains($0.bookId) }
        allPersistedBookmarks.removeAll { bookIds.contains($0.bookId) }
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
        if ids != continueReadingBookIds {
            continueReadingBookIds = ids
        }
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
        allPersistedHistory.removeAll { $0.bookId == entry.bookId }
        allPersistedHistory.insert(entry, at: 0)
        var updated = history
        updated.removeAll { $0.bookId == entry.bookId }
        updated.insert(entry, at: 0)
        if updated.count > Self.historyLimit {
            updated.removeLast(updated.count - Self.historyLimit)
        }
        history = updated
    }

    /// Removes the visible history and every other entry of `bookIds`. Returns the books that had one.
    func clearHistory(ofBooks bookIds: Set<String>) -> Set<String> {
        let targets = bookIds.union(history.map(\.bookId))
        let cleared = Set(allPersistedHistory.map(\.bookId)).intersection(targets)
        allPersistedHistory.removeAll { cleared.contains($0.bookId) }
        if !history.isEmpty {
            history = []
        }
        return cleared
    }

    // MARK: Bookmarks

    /// Bookmarks of one book sorted by position (O(1) dictionary lookup).
    public func bookmarks(forBookId bookId: String) -> [ShioriBookmark] {
        bookmarksByBookId[bookId] ?? []
    }

    /// O(1) lookup of the bookmark on a specific page.
    public func bookmark(forBookId bookId: String, pageIndex: Int) -> ShioriBookmark? {
        _ = bookmarksByBookId[bookId]
        return bookmarkPageLookup[bookId]?[pageIndex]
    }

    /// First bookmark on `pageIndex`, in position order, that satisfies `predicate`. A text chapter is one page index,
    /// so several bookmarks can share it.
    public func bookmark(
        forBookId bookId: String,
        pageIndex: Int,
        where predicate: (ShioriBookmark) -> Bool,
    ) -> ShioriBookmark? {
        bookmarksByBookId[bookId]?.first { $0.pageIndex == pageIndex && predicate($0) }
    }

    private static func isInPositionOrder(_ lhs: ShioriBookmark, _ rhs: ShioriBookmark) -> Bool {
        (lhs.pageIndex, lhs.chapterProgress ?? 0) < (rhs.pageIndex, rhs.chapterProgress ?? 0)
    }

    private func replaceBookmarks(_ marks: [ShioriBookmark]) {
        bookmarks = marks
        var grouped: [String: [ShioriBookmark]] = [:]
        for mark in marks {
            grouped[mark.bookId, default: []].append(mark)
        }
        var lookup: [String: [Int: ShioriBookmark]] = [:]
        for (bookId, list) in grouped {
            let sorted = list.sorted(by: Self.isInPositionOrder)
            grouped[bookId] = sorted
            var pages: [Int: ShioriBookmark] = [:]
            for mark in sorted where pages[mark.pageIndex] == nil {
                pages[mark.pageIndex] = mark
            }
            lookup[bookId] = pages
        }
        let affected = Set(bookmarksByBookId.keys).union(grouped.keys)
        bookmarksByBookId = grouped
        bookmarkPageLookup = lookup
        for bookId in affected {
            refreshBookmarkColor(bookId: bookId)
        }
    }

    /// Inserts or replaces (by `id`) a bookmark.
    func upsertBookmark(_ mark: ShioriBookmark) {
        Self.upsert(mark, in: &allPersistedBookmarks)
        Self.upsert(mark, in: &bookmarks)
        rebuildBookmarkIndex(bookId: mark.bookId)
    }

    private static func upsert(_ mark: ShioriBookmark, in marks: inout [ShioriBookmark]) {
        if let index = marks.firstIndex(where: { $0.id == mark.id }) {
            marks[index] = mark
        } else {
            marks.insert(mark, at: 0)
        }
    }

    @discardableResult
    func removeBookmark(id: String) -> ShioriBookmark? {
        guard let idx = bookmarks.firstIndex(where: { $0.id == id }) else { return nil }
        var all = bookmarks
        let removed = all.remove(at: idx)
        bookmarks = all
        allPersistedBookmarks.removeAll { $0.id == id }
        rebuildBookmarkIndex(bookId: removed.bookId)
        return removed
    }

    private func rebuildBookmarkIndex(bookId: String) {
        let sorted = bookmarks.filter { $0.bookId == bookId }.sorted(by: Self.isInPositionOrder)
        if sorted.isEmpty {
            bookmarksByBookId.removeValue(forKey: bookId)
            bookmarkPageLookup.removeValue(forKey: bookId)
        } else {
            bookmarksByBookId[bookId] = sorted
            var pages: [Int: ShioriBookmark] = [:]
            for mark in sorted where pages[mark.pageIndex] == nil {
                pages[mark.pageIndex] = mark
            }
            bookmarkPageLookup[bookId] = pages
        }
        refreshBookmarkColor(bookId: bookId)
    }

    private func refreshBookmarkColor(bookId: String) {
        guard let state = states[bookId] else { return }
        let color = bookmarksByBookId[bookId]?.first?.ribbonColor
        if state.bookmarkColor != color {
            state.bookmarkColor = color
        }
    }
}
