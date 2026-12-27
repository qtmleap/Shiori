import Foundation

public struct MangaSeriesGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public var books: [MangaItem]

    public init(id: String, name: String, books: [MangaItem]) {
        self.id = id
        self.name = name
        self.books = books
    }

    /// Stable book IDs of this group. Snapshot `books` copies may carry stale reading progress;
    /// resolve live values with `LibraryStore.book(id:)` / `CatalogStore.book(id:)` before opening a reader.
    public var bookIds: [String] {
        books.map(\.id)
    }

    public var representativeBook: MangaItem? {
        books.first
    }

    public var latestActivityDate: Date {
        books.compactMap(\.lastReadDate).max() ?? books.map(\.dateAdded).max() ?? .distantPast
    }
}
