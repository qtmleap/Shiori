import Foundation
import SwiftData

// MARK: - Shared Schema

public enum ShioriPersistenceSchema {
    public static let schema = Schema([
        CachedBookEntity.self,
        CachedBookmarkEntity.self,
        CachedReadingHistoryEntity.self,
        CachedCustomShelfEntity.self,
        CachedJellyfinFolderEntity.self,
    ])

    public static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let config = if inMemory {
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            ModelConfiguration("ShioriStore", schema: schema, isStoredInMemoryOnly: false)
        }
        return try ModelContainer(for: schema, configurations: [config])
    }
}

/// Plain `Sendable` values loaded from SwiftData in one background pass.
public struct PersistedLibrarySnapshot: Sendable {
    public var books: [MangaItem]
    public var bookmarks: [ShioriBookmark]
    public var history: [ReadingHistoryEntry]
    public var shelves: [CustomShelf]

    public init(
        books: [MangaItem] = [],
        bookmarks: [ShioriBookmark] = [],
        history: [ReadingHistoryEntry] = [],
        shelves: [CustomShelf] = [],
    ) {
        self.books = books
        self.bookmarks = bookmarks
        self.history = history
        self.shelves = shelves
    }
}

/// One coalesced write transaction. Enqueue order semantics are "latest wins" per key.
public struct PersistenceBatch: Sendable {
    public struct FolderSave: Sendable {
        public var serverId: String
        public var parentId: String
        public var items: [JellyfinBaseItem]
    }

    public var bookUpserts: [String: MangaItem] = [:]
    public var bookDeletes: Set<String> = []
    public var bookmarkUpserts: [String: ShioriBookmark] = [:]
    public var bookmarkDeletes: Set<String> = []
    public var bookmarkDeletesForBooks: Set<String> = []
    /// Keyed by `bookId` (one history row per book).
    public var historyUpserts: [String: ReadingHistoryEntry] = [:]
    public var historyDeletesForBooks: Set<String> = []
    public var historyReplacement: [ReadingHistoryEntry]?
    public var shelvesReplacement: [CustomShelf]?
    /// Keyed by `"serverId::parentId"`.
    public var folderSaves: [String: FolderSave] = [:]

    public init() {}

    public var isEmpty: Bool {
        bookUpserts.isEmpty && bookDeletes.isEmpty &&
            bookmarkUpserts.isEmpty && bookmarkDeletes.isEmpty && bookmarkDeletesForBooks.isEmpty &&
            historyUpserts.isEmpty && historyDeletesForBooks.isEmpty && historyReplacement == nil &&
            shelvesReplacement == nil && folderSaves.isEmpty
    }

    public mutating func upsertBook(_ item: MangaItem) {
        bookDeletes.remove(item.id)
        bookUpserts[item.id] = item
    }

    public mutating func deleteBook(id: String) {
        bookUpserts.removeValue(forKey: id)
        bookDeletes.insert(id)
    }

    public mutating func upsertBookmark(_ mark: ShioriBookmark) {
        bookmarkDeletes.remove(mark.id)
        bookmarkUpserts[mark.id] = mark
    }

    public mutating func deleteBookmark(id: String) {
        bookmarkUpserts.removeValue(forKey: id)
        bookmarkDeletes.insert(id)
    }

    public mutating func deleteBookmarks(forBookId bookId: String) {
        bookmarkUpserts = bookmarkUpserts.filter { $0.value.bookId != bookId }
        bookmarkDeletesForBooks.insert(bookId)
    }

    public mutating func upsertHistory(_ entry: ReadingHistoryEntry) {
        historyUpserts[entry.bookId] = entry
    }

    public mutating func deleteHistory(forBookId bookId: String) {
        historyUpserts.removeValue(forKey: bookId)
        historyDeletesForBooks.insert(bookId)
    }

    public mutating func replaceHistory(_ entries: [ReadingHistoryEntry]) {
        historyUpserts.removeAll()
        historyDeletesForBooks.removeAll()
        historyReplacement = entries
    }

    public mutating func replaceShelves(_ shelves: [CustomShelf]) {
        shelvesReplacement = shelves
    }

    public mutating func saveFolder(serverId: String, parentId: String, items: [JellyfinBaseItem]) {
        folderSaves["\(serverId)::\(parentId)"] = FolderSave(serverId: serverId, parentId: parentId, items: items)
    }
}
