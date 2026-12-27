import Foundation

// MARK: - Book Access

extension CatalogStore {
    /// All books (live values). Subscribes the caller to `revision`.
    public var books: [MangaItem] {
        _ = revision
        return storage
    }

    public var isEmpty: Bool {
        _ = revision
        return storage.isEmpty
    }

    public var count: Int {
        _ = revision
        return storage.count
    }

    /// O(1) live lookup. Always returns current reading progress (unlike snapshot group copies).
    public func book(id: String) -> MangaItem? {
        _ = revision
        return itemsById[id]
    }

    /// O(k) live lookup preserving the given order; unknown IDs are skipped.
    public func books(ids: [String]) -> [MangaItem] {
        _ = revision
        return ids.compactMap { itemsById[$0] }
    }

    /// Live ID → item dictionary (maintained incrementally; returning it is O(1) copy-on-write).
    public var booksById: [String: MangaItem] {
        _ = revision
        return itemsById
    }

    /// Returns the live copy of `book` (falls back to `book` when it is no longer in the catalog).
    public func live(_ item: MangaItem) -> MangaItem {
        book(id: item.id) ?? item
    }

    /// Pre-computed derived keys for a catalog book (computed on demand for unknown books).
    public func derived(for book: MangaItem) -> BookDerived {
        if let cached = derivedById[book.id], let stored = peek(id: book.id), stored.hasSameCatalogFields(as: book) {
            return cached
        }
        return BookDerived(book: book)
    }

    public func derived(forBookId id: String) -> BookDerived? {
        derivedById[id]
    }
}
