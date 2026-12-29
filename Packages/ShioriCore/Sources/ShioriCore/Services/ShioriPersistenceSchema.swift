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
        PendingRemoteMutationEntity.self,
    ])

    /// The only place that opens the library database. Every schema change so far only added entities and optional
    /// attributes, so SwiftData's automatic lightweight migration converts all earlier (unversioned) stores. A staged
    /// `SchemaMigrationPlan` would reject the ones it does not list.
    public static func makeContainer(spec: PersistenceStoreSpec) throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: [makeConfiguration(spec: spec)])
    }

    /// The library stays on this device: SwiftData's default would mirror it to iCloud as soon as the app gets a CloudKit
    /// entitlement.
    static func makeConfiguration(spec: PersistenceStoreSpec) -> ModelConfiguration {
        switch spec {
            case .inMemory:
                ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            case .defaultStore:
                ModelConfiguration(
                    PersistenceStoreSpec.storeName,
                    schema: schema,
                    isStoredInMemoryOnly: false,
                    cloudKitDatabase: .none,
                )
            case let .customURL(url):
                ModelConfiguration(PersistenceStoreSpec.storeName, schema: schema, url: url, cloudKitDatabase: .none)
        }
    }

    public static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        try makeContainer(spec: inMemory ? .inMemory : .appDefault)
    }

    /// Container at an explicit location (cold restart and recovery tests).
    static func makeContainer(url: URL) throws -> ModelContainer {
        try makeContainer(spec: .customURL(url))
    }
}

public enum PersistenceWriteError: LocalizedError, Equatable, Sendable {
    /// The store could not be loaded at launch, so nothing is written to it.
    case readOnlyStore

    public var errorDescription: String? {
        ShioriL10n.text("ライブラリデータを読み込めませんでした")
    }
}

/// Plain `Sendable` values loaded from SwiftData in one background pass.
public struct PersistedLibrarySnapshot: Sendable {
    public var books: [MangaItem]
    public var bookmarks: [ShioriBookmark]
    public var history: [ReadingHistoryEntry]
    public var shelves: [CustomShelf]
    public var pendingMutations: [PendingRemoteMutation]
    /// Stored books with a source this version does not know. They stay in the database but are not in `books`.
    public var skippedBookCount: Int
    /// IDs of those books. They are taken: nothing may be shown, sent or stored under them.
    public var skippedBookIds: Set<String>
    /// Stored outbox rows this version cannot read. They stay in the database but are not in `pendingMutations`.
    public var skippedPendingMutationCount: Int

    public init(
        books: [MangaItem] = [],
        bookmarks: [ShioriBookmark] = [],
        history: [ReadingHistoryEntry] = [],
        shelves: [CustomShelf] = [],
        pendingMutations: [PendingRemoteMutation] = [],
        skippedBookCount: Int = 0,
        skippedBookIds: Set<String> = [],
        skippedPendingMutationCount: Int = 0,
    ) {
        self.books = books
        self.bookmarks = bookmarks
        self.history = history
        self.shelves = shelves
        self.pendingMutations = pendingMutations
        self.skippedBookCount = skippedBookCount
        self.skippedBookIds = skippedBookIds
        self.skippedPendingMutationCount = skippedPendingMutationCount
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
    /// Outbox rows keyed by `PendingRemoteMutationKey.storageKey`.
    public var pendingMutationUpserts: [String: PendingRemoteMutation] = [:]
    public var pendingMutationDeletes: Set<String> = []
    public var pendingMutationDeletesForBooks: Set<String> = []

    public init() {}

    public var isEmpty: Bool {
        bookUpserts.isEmpty && bookDeletes.isEmpty &&
            bookmarkUpserts.isEmpty && bookmarkDeletes.isEmpty && bookmarkDeletesForBooks.isEmpty &&
            historyUpserts.isEmpty && historyDeletesForBooks.isEmpty && historyReplacement == nil &&
            shelvesReplacement == nil && folderSaves.isEmpty &&
            pendingMutationUpserts.isEmpty && pendingMutationDeletes.isEmpty && pendingMutationDeletesForBooks.isEmpty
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

    public mutating func upsertPendingMutation(_ mutation: PendingRemoteMutation) {
        pendingMutationDeletes.remove(mutation.key.storageKey)
        pendingMutationUpserts[mutation.key.storageKey] = mutation
    }

    public mutating func deletePendingMutation(storageKey: String) {
        pendingMutationUpserts.removeValue(forKey: storageKey)
        pendingMutationDeletes.insert(storageKey)
    }

    public mutating func deletePendingMutations(forBookId bookId: String) {
        pendingMutationUpserts = pendingMutationUpserts.filter { $0.value.key.bookId != bookId }
        pendingMutationDeletesForBooks.insert(bookId)
    }
}
