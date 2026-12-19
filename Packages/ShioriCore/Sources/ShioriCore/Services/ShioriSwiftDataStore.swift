import Foundation
import SwiftData

@Model
public final class CachedBookEntity {
    @Attribute(.unique) public var id: String
    public var title: String
    public var seriesName: String?
    public var volumeNumber: Double?
    public var author: String?
    public var overview: String?
    public var sourceRaw: String

    public var jellyfinItemId: String?
    public var jellyfinParentId: String?
    public var primaryImageTag: String?
    public var serverURL: String?

    public var localFileName: String?
    public var fileExtension: String
    public var fileSizeBytes: Int64?
    public var optimizedQualityRaw: String?

    public var currentPage: Int
    public var totalPages: Int
    public var isCompleted: Bool
    public var isFavorite: Bool
    public var lastReadDate: Date?
    public var dateAdded: Date

    public var preferredDirectionRaw: String?
    public var singleCoverOverride: Bool?
    public var spreadShiftOverride: Bool?
    public var preferredSpreadModeRaw: String?
    public var preferredVerticalMode: Bool?
    public var preferredMarginCrop: Bool?

    public var shelfIds: [String]
    public var tags: [String]
    public var genres: [String]
    public var publicationYear: Int?
    public var lastSyncedAt: Date?

    public init(from item: MangaItem, syncedAt: Date? = Date()) {
        self.id = item.id
        self.title = item.title
        self.seriesName = item.seriesName
        self.volumeNumber = item.volumeNumber
        self.author = item.author
        self.overview = item.overview
        self.sourceRaw = item.source.rawValue
        self.jellyfinItemId = item.jellyfinItemId
        self.jellyfinParentId = item.jellyfinParentId
        self.primaryImageTag = item.primaryImageTag
        self.serverURL = item.serverURL
        self.localFileName = item.localFileName
        self.fileExtension = item.fileExtension
        self.fileSizeBytes = item.fileSizeBytes
        self.optimizedQualityRaw = item.optimizedQuality?.rawValue
        self.currentPage = item.currentPage
        self.totalPages = item.totalPages
        self.isCompleted = item.isCompleted
        self.isFavorite = item.isFavorite
        self.lastReadDate = item.lastReadDate
        self.dateAdded = item.dateAdded
        self.preferredDirectionRaw = item.preferredDirection?.rawValue
        self.singleCoverOverride = item.singleCoverOverride
        self.spreadShiftOverride = item.spreadShiftOverride
        self.preferredSpreadModeRaw = item.preferredSpreadMode?.rawValue
        self.preferredVerticalMode = item.preferredVerticalMode
        self.preferredMarginCrop = item.preferredMarginCrop
        self.shelfIds = item.shelfIds
        self.tags = item.tags
        self.genres = item.genres
        self.publicationYear = item.publicationYear
        self.lastSyncedAt = syncedAt
    }

    public func update(from item: MangaItem, syncedAt: Date? = nil) {
        title = item.title
        seriesName = item.seriesName
        volumeNumber = item.volumeNumber
        author = item.author
        overview = item.overview
        sourceRaw = item.source.rawValue
        jellyfinItemId = item.jellyfinItemId
        jellyfinParentId = item.jellyfinParentId
        primaryImageTag = item.primaryImageTag
        serverURL = item.serverURL
        localFileName = item.localFileName
        fileExtension = item.fileExtension
        fileSizeBytes = item.fileSizeBytes
        optimizedQualityRaw = item.optimizedQuality?.rawValue
        currentPage = item.currentPage
        totalPages = item.totalPages
        isCompleted = item.isCompleted
        isFavorite = item.isFavorite
        lastReadDate = item.lastReadDate
        dateAdded = item.dateAdded
        preferredDirectionRaw = item.preferredDirection?.rawValue
        singleCoverOverride = item.singleCoverOverride
        spreadShiftOverride = item.spreadShiftOverride
        preferredSpreadModeRaw = item.preferredSpreadMode?.rawValue
        preferredVerticalMode = item.preferredVerticalMode
        preferredMarginCrop = item.preferredMarginCrop
        shelfIds = item.shelfIds
        tags = item.tags
        genres = item.genres
        publicationYear = item.publicationYear
        if let syncedAt {
            lastSyncedAt = syncedAt
        }
    }

    /// `true` when this row already stores exactly `item` (lets batch upserts skip unchanged rows so SwiftData
    /// does not mark every row dirty on each sync).
    public func matches(_ item: MangaItem) -> Bool {
        toMangaItem() == item
    }

    public func toMangaItem() -> MangaItem {
        MangaItem(
            id: id,
            title: title,
            seriesName: seriesName,
            volumeNumber: volumeNumber,
            author: author,
            overview: overview,
            source: BookSource(rawValue: sourceRaw) ?? .local,
            jellyfinItemId: jellyfinItemId,
            jellyfinParentId: jellyfinParentId,
            primaryImageTag: primaryImageTag,
            serverURL: serverURL,
            localFileName: localFileName,
            fileExtension: fileExtension,
            fileSizeBytes: fileSizeBytes,
            optimizedQuality: optimizedQualityRaw.flatMap(DownloadQuality.init(rawValue:)),
            currentPage: currentPage,
            totalPages: totalPages,
            isCompleted: isCompleted,
            isFavorite: isFavorite,
            lastReadDate: lastReadDate,
            dateAdded: dateAdded,
            preferredDirection: preferredDirectionRaw.flatMap(ReadingDirection.init(rawValue:)),
            singleCoverOverride: singleCoverOverride,
            spreadShiftOverride: spreadShiftOverride,
            preferredSpreadMode: preferredSpreadModeRaw.flatMap(SpreadMode.init(rawValue:)),
            preferredVerticalMode: preferredVerticalMode,
            preferredMarginCrop: preferredMarginCrop,
            shelfIds: shelfIds,
            tags: tags,
            genres: genres,
            publicationYear: publicationYear
        )
    }
}

@Model
public final class CachedBookmarkEntity {
    @Attribute(.unique) public var id: String
    public var bookId: String
    public var bookTitle: String
    public var pageIndex: Int
    public var totalPages: Int
    public var chapterTitle: String?
    public var note: String
    public var ribbonColorRaw: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(from mark: ShioriBookmark) {
        self.id = mark.id
        self.bookId = mark.bookId
        self.bookTitle = mark.bookTitle
        self.pageIndex = mark.pageIndex
        self.totalPages = mark.totalPages
        self.chapterTitle = mark.chapterTitle
        self.note = mark.note
        self.ribbonColorRaw = mark.ribbonColor.rawValue
        self.createdAt = mark.createdAt
        self.updatedAt = mark.updatedAt
    }

    public func update(from mark: ShioriBookmark) {
        bookId = mark.bookId
        bookTitle = mark.bookTitle
        pageIndex = mark.pageIndex
        totalPages = mark.totalPages
        chapterTitle = mark.chapterTitle
        note = mark.note
        ribbonColorRaw = mark.ribbonColor.rawValue
        updatedAt = mark.updatedAt
    }

    public func toBookmark() -> ShioriBookmark {
        ShioriBookmark(
            id: id,
            bookId: bookId,
            bookTitle: bookTitle,
            pageIndex: pageIndex,
            totalPages: totalPages,
            chapterTitle: chapterTitle,
            note: note,
            ribbonColor: BookmarkRibbonColor(rawValue: ribbonColorRaw) ?? .crimson,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

@Model
public final class CachedReadingHistoryEntity {
    @Attribute(.unique) public var id: String
    public var bookId: String
    public var bookTitle: String
    public var pageIndex: Int
    public var totalPages: Int
    public var readAt: Date

    public init(from entry: ReadingHistoryEntry) {
        self.id = entry.id
        self.bookId = entry.bookId
        self.bookTitle = entry.bookTitle
        self.pageIndex = entry.pageIndex
        self.totalPages = entry.totalPages
        self.readAt = entry.readAt
    }

    public func toEntry() -> ReadingHistoryEntry {
        ReadingHistoryEntry(
            id: id,
            bookId: bookId,
            bookTitle: bookTitle,
            pageIndex: pageIndex,
            totalPages: totalPages,
            readAt: readAt
        )
    }
}

@Model
public final class CachedCustomShelfEntity {
    @Attribute(.unique) public var id: String
    public var name: String
    public var iconName: String
    public var appearanceOverrideRaw: String?
    public var sortOrder: Int
    public var createdAt: Date

    public init(from shelf: CustomShelf, sortOrder: Int) {
        self.id = shelf.id
        self.name = shelf.name
        self.iconName = shelf.iconName
        self.appearanceOverrideRaw = shelf.appearanceOverride?.rawValue
        self.sortOrder = sortOrder
        self.createdAt = shelf.createdAt
    }

    public func toShelf() -> CustomShelf {
        CustomShelf(
            id: id,
            name: name,
            iconName: iconName,
            appearanceOverride: appearanceOverrideRaw.flatMap(ShelfAppearance.init(rawValue:)),
            createdAt: createdAt
        )
    }
}

@Model
public final class CachedJellyfinFolderEntity {
    @Attribute(.unique) public var cacheKey: String
    public var serverId: String
    public var parentId: String
    public var itemId: String
    public var name: String
    public var itemType: String?
    public var collectionType: String?
    public var isFolder: Bool
    public var primaryImageTag: String?
    public var path: String?
    public var sortIndex: Int
    public var lastSyncedAt: Date

    public init(serverId: String, parentId: String, item: JellyfinBaseItem, sortIndex: Int) {
        self.cacheKey = "\(serverId)::\(parentId)::\(item.id)"
        self.serverId = serverId
        self.parentId = parentId
        self.itemId = item.id
        self.name = item.name
        self.itemType = item.type
        self.collectionType = item.collectionType
        self.isFolder = item.isDirectory
        self.primaryImageTag = item.primaryImageTag
        self.path = item.path
        self.sortIndex = sortIndex
        self.lastSyncedAt = Date()
    }

    public func toJellyfinItem() -> JellyfinBaseItem {
        JellyfinBaseItem(
            id: itemId,
            name: name,
            type: itemType,
            collectionType: collectionType,
            isFolder: isFolder,
            parentId: parentId == "ROOT" ? nil : parentId,
            path: path,
            imageTags: primaryImageTag.map { ["Primary": $0] }
        )
    }
}


// MARK: - Shared Schema

public enum ShioriPersistenceSchema {
    public static let schema = Schema([
        CachedBookEntity.self,
        CachedBookmarkEntity.self,
        CachedReadingHistoryEntity.self,
        CachedCustomShelfEntity.self,
        CachedJellyfinFolderEntity.self
    ])

    public static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            config = ModelConfiguration("ShioriStore", schema: schema, isStoredInMemoryOnly: false)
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

    public init(books: [MangaItem] = [], bookmarks: [ShioriBookmark] = [], history: [ReadingHistoryEntry] = [], shelves: [CustomShelf] = []) {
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

/// Background SwiftData model actor: every write from `LibraryStore` lands here, off the main thread,
/// coalesced into a single `save()` per `PersistenceBatch`.
///
/// Conforms to SwiftData's `ModelActor` but pins its executor to a private `DispatchSerialQueue`
/// (instead of the `@ModelActor` macro's `DefaultSerialModelExecutor`, which was observed executing on the
/// main thread on iOS 18 even when created from a detached task). The `ModelContext` is created on that queue,
/// so every actor-isolated method — and all SwiftData work — runs off the main thread.
public actor ShioriPersistenceActor: ModelActor {
    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor
    private nonisolated let queue: DispatchSerialQueue

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    public init(modelContainer: ModelContainer) {
        let queue = DispatchSerialQueue(label: "jp.qleap.shiori.persistence", qos: .utility)
        let context: ModelContext = queue.sync {
            let context = ModelContext(modelContainer)
            context.autosaveEnabled = false
            return context
        }
        self.queue = queue
        self.modelContainer = modelContainer
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: context)
    }

    public static func makeInBackground(container: ModelContainer) async -> ShioriPersistenceActor {
        ShioriPersistenceActor(modelContainer: container)
    }

    // MARK: Reads

    public func loadSnapshot() -> PersistedLibrarySnapshot {
        let books = ((try? modelContext.fetch(FetchDescriptor<CachedBookEntity>())) ?? []).map { $0.toMangaItem() }
        let bookmarks = ((try? modelContext.fetch(FetchDescriptor<CachedBookmarkEntity>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        ))) ?? []).map { $0.toBookmark() }
        let history = ((try? modelContext.fetch(FetchDescriptor<CachedReadingHistoryEntity>(
            sortBy: [SortDescriptor(\.readAt, order: .reverse)]
        ))) ?? []).map { $0.toEntry() }
        let shelves = ((try? modelContext.fetch(FetchDescriptor<CachedCustomShelfEntity>(
            sortBy: [SortDescriptor(\.sortOrder)]
        ))) ?? []).map { $0.toShelf() }
        return PersistedLibrarySnapshot(books: books, bookmarks: bookmarks, history: history, shelves: shelves)
    }

    public func fetchCachedJellyfinFolder(serverId: String, parentId: String) -> [JellyfinBaseItem] {
        let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
            predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId },
            sortBy: [SortDescriptor(\.sortIndex)]
        )
        return ((try? modelContext.fetch(descriptor)) ?? []).map { $0.toJellyfinItem() }
    }

    // MARK: Writes

    /// Diff-only batch upsert: rows whose stored values already equal the item are left untouched
    /// (no dirtying, no `lastSyncedAt` churn). Returns the number of inserted or modified rows.
    @discardableResult
    public func upsertBooksBatch(_ items: [MangaItem]) -> Int {
        let changed = ShioriBookWriter.upsert(items, in: modelContext)
        if modelContext.hasChanges { try? modelContext.save() }
        return changed
    }

    public func apply(_ batch: PersistenceBatch) {
        guard !batch.isEmpty else { return }
        let context = modelContext

        // Books
        for id in batch.bookDeletes {
            let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == id })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        ShioriBookWriter.upsert(Array(batch.bookUpserts.values), in: context)

        // Bookmarks
        for bookId in batch.bookmarkDeletesForBooks {
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        for id in batch.bookmarkDeletes {
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == id })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        for mark in batch.bookmarkUpserts.values {
            let targetId = mark.id
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == targetId })
            if let existing = try? context.fetch(descriptor).first {
                existing.update(from: mark)
            } else {
                context.insert(CachedBookmarkEntity(from: mark))
            }
        }

        // History
        if let replacement = batch.historyReplacement {
            for entity in (try? context.fetch(FetchDescriptor<CachedReadingHistoryEntity>())) ?? [] {
                context.delete(entity)
            }
            for entry in replacement.prefix(120) {
                context.insert(CachedReadingHistoryEntity(from: entry))
            }
        }
        for bookId in batch.historyDeletesForBooks {
            let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        for entry in batch.historyUpserts.values {
            let targetBookId = entry.bookId
            let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == targetBookId })
            if let existing = try? context.fetch(descriptor).first {
                existing.bookTitle = entry.bookTitle
                existing.pageIndex = entry.pageIndex
                existing.totalPages = entry.totalPages
                existing.readAt = entry.readAt
            } else {
                context.insert(CachedReadingHistoryEntity(from: entry))
            }
        }

        // Shelves
        if let shelves = batch.shelvesReplacement {
            for entity in (try? context.fetch(FetchDescriptor<CachedCustomShelfEntity>())) ?? [] {
                context.delete(entity)
            }
            for (idx, shelf) in shelves.enumerated() {
                context.insert(CachedCustomShelfEntity(from: shelf, sortOrder: idx))
            }
        }

        // Jellyfin folder cache
        for save in batch.folderSaves.values {
            let serverId = save.serverId
            let parentId = save.parentId
            let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
                predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId }
            )
            for existing in (try? context.fetch(descriptor)) ?? [] { context.delete(existing) }
            for (idx, item) in save.items.enumerated() {
                context.insert(CachedJellyfinFolderEntity(serverId: serverId, parentId: parentId, item: item, sortIndex: idx))
            }
        }

        if context.hasChanges {
            try? context.save()
        }
    }
}

/// Shared diff-only book upsert used by both the background actor and the synchronous main-context store.
enum ShioriBookWriter {
    @discardableResult
    static func upsert(_ items: [MangaItem], in context: ModelContext, now: Date = Date()) -> Int {
        guard !items.isEmpty else { return 0 }
        var byId: [String: CachedBookEntity] = [:]
        if items.count > 24 {
            let all = (try? context.fetch(FetchDescriptor<CachedBookEntity>())) ?? []
            byId.reserveCapacity(all.count)
            for entity in all { byId[entity.id] = entity }
        } else {
            for item in items {
                let targetId = item.id
                let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == targetId })
                if let entity = try? context.fetch(descriptor).first {
                    byId[targetId] = entity
                }
            }
        }

        var changed = 0
        for item in items {
            if let existing = byId[item.id] {
                guard !existing.matches(item) else { continue }
                existing.update(from: item, syncedAt: now)
                changed += 1
            } else {
                let entity = CachedBookEntity(from: item, syncedAt: now)
                context.insert(entity)
                byId[item.id] = entity
                changed += 1
            }
        }
        return changed
    }
}

/// Main-actor write queue in front of `ShioriPersistenceActor`.
///
/// - Writes are merged into one pending `PersistenceBatch` (latest wins per key) and drained after a short
///   coalescing delay as a single background transaction.
/// - Drains are chained, so transactions always land in enqueue order (no stale page overwriting a newer one).
/// - Call `flush()` when backgrounding / closing the reader.
@MainActor
public final class ShioriPersistenceWriter {
    public let container: ModelContainer
    private let actorTask: Task<ShioriPersistenceActor, Never>
    private var pending = PersistenceBatch()
    private var debounceTask: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    public var coalescingDelayNanoseconds: UInt64

    public init(container: ModelContainer, coalescingDelay: TimeInterval = 0.4) {
        self.container = container
        self.coalescingDelayNanoseconds = UInt64(max(0, coalescingDelay) * 1_000_000_000)
        self.actorTask = Task.detached(priority: .utility) {
            ShioriPersistenceActor(modelContainer: container)
        }
    }

    /// The background actor (created off the main thread).
    public func persistenceActor() async -> ShioriPersistenceActor {
        await actorTask.value
    }

    public var hasPendingWrites: Bool { !pending.isEmpty || tail != nil }

    public func enqueue(_ mutate: (inout PersistenceBatch) -> Void) {
        mutate(&pending)
        scheduleDrain()
    }

    public func upsertBook(_ item: MangaItem) { enqueue { $0.upsertBook(item) } }
    public func upsertBooks(_ items: [MangaItem]) {
        guard !items.isEmpty else { return }
        enqueue { batch in items.forEach { batch.upsertBook($0) } }
    }

    private func scheduleDrain() {
        guard debounceTask == nil else { return }
        let delay = coalescingDelayNanoseconds
        debounceTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let self else { return }
            self.debounceTask = nil
            self.drainNow()
        }
    }

    /// Hands the pending batch to the background actor immediately (non-blocking).
    public func drainNow() {
        debounceTask?.cancel()
        debounceTask = nil
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = PersistenceBatch()
        let previous = tail
        let actorTask = actorTask
        let task = Task.detached(priority: .utility) {
            await previous?.value
            let actor = await actorTask.value
            await actor.apply(batch)
        }
        tail = task
        Task { [weak self] in
            await task.value
            guard let self, self.tail == task else { return }
            self.tail = nil
        }
    }

    /// Drains everything and waits until all queued transactions are committed.
    public func flush() async {
        drainNow()
        while let current = tail {
            await current.value
            if tail == current { tail = nil }
        }
    }
}

// MARK: - Synchronous main-context store (compatibility / tests / tiny reads)

/// SwiftData-backed local cache & persistence engine (synchronous main-context API).
///
/// `LibraryStore` no longer writes through this type — all app writes go through
/// `ShioriPersistenceWriter` → `ShioriPersistenceActor` in the background. This class remains for tests,
/// small synchronous reads (e.g. cached Jellyfin folder listings) and backwards compatibility.
@MainActor
public final class ShioriSwiftDataStore {
    public let container: ModelContainer
    private let context: ModelContext

    public init(inMemory: Bool = false) throws {
        self.container = try ShioriPersistenceSchema.makeContainer(inMemory: inMemory)
        self.context = ModelContext(container)
        self.context.autosaveEnabled = false
    }

    public init(container: ModelContainer) {
        self.container = container
        self.context = ModelContext(container)
        self.context.autosaveEnabled = false
    }

    // MARK: - Books

    public func fetchAllBooks() -> [MangaItem] {
        let descriptor = FetchDescriptor<CachedBookEntity>()
        guard let entities = try? context.fetch(descriptor) else { return [] }
        return entities.map { $0.toMangaItem() }
    }

    public func upsertBook(_ item: MangaItem) {
        upsertBooksBatch([item])
    }

    /// Diff-only: unchanged rows are not modified. Returns the number of inserted / modified rows.
    @discardableResult
    public func upsertBooksBatch(_ items: [MangaItem]) -> Int {
        let changed = ShioriBookWriter.upsert(items, in: context)
        if context.hasChanges { try? context.save() }
        return changed
    }

    public func deleteBook(id: String) {
        let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == id })
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
            try? context.save()
        }
    }

    // MARK: - Bookmarks

    public func fetchAllBookmarks() -> [ShioriBookmark] {
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toBookmark() }
    }

    public func upsertBookmark(_ mark: ShioriBookmark) {
        let targetId = mark.id
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == targetId })
        if let existing = try? context.fetch(descriptor).first {
            existing.update(from: mark)
        } else {
            context.insert(CachedBookmarkEntity(from: mark))
        }
        try? context.save()
    }

    public func deleteBookmark(id: String) {
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == id })
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
            try? context.save()
        }
    }

    public func deleteBookmarks(forBookId bookId: String) {
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.bookId == bookId })
        for entity in (try? context.fetch(descriptor)) ?? [] {
            context.delete(entity)
        }
        try? context.save()
    }

    // MARK: - Reading History

    public func fetchAllHistory() -> [ReadingHistoryEntry] {
        let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(sortBy: [SortDescriptor(\.readAt, order: .reverse)])
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toEntry() }
    }

    public func replaceHistory(_ entries: [ReadingHistoryEntry]) {
        let existing = (try? context.fetch(FetchDescriptor<CachedReadingHistoryEntity>())) ?? []
        for entity in existing { context.delete(entity) }
        for entry in entries.prefix(120) {
            context.insert(CachedReadingHistoryEntity(from: entry))
        }
        try? context.save()
    }

    public func appendHistory(_ entry: ReadingHistoryEntry) {
        context.insert(CachedReadingHistoryEntity(from: entry))
        try? context.save()
    }

    /// Lightweight single-book history upsert so page turns never delete and re-insert all 100 rows.
    public func upsertHistoryEntry(_ entry: ReadingHistoryEntry) {
        let targetBookId = entry.bookId
        let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == targetBookId })
        if let existing = try? context.fetch(descriptor).first {
            existing.bookTitle = entry.bookTitle
            existing.pageIndex = entry.pageIndex
            existing.totalPages = entry.totalPages
            existing.readAt = entry.readAt
        } else {
            context.insert(CachedReadingHistoryEntity(from: entry))
        }
        try? context.save()
    }

    // MARK: - Custom Shelves

    public func fetchAllShelves() -> [CustomShelf] {
        let descriptor = FetchDescriptor<CachedCustomShelfEntity>(sortBy: [SortDescriptor(\.sortOrder)])
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toShelf() }
    }

    public func replaceShelves(_ shelves: [CustomShelf]) {
        let existing = (try? context.fetch(FetchDescriptor<CachedCustomShelfEntity>())) ?? []
        for entity in existing { context.delete(entity) }
        for (idx, shelf) in shelves.enumerated() {
            context.insert(CachedCustomShelfEntity(from: shelf, sortOrder: idx))
        }
        try? context.save()
    }

    // MARK: - Cached Remote Jellyfin Folder Listings

    public func fetchCachedJellyfinFolder(serverId: String, parentId: String) -> [JellyfinBaseItem] {
        let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
            predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId },
            sortBy: [SortDescriptor(\.sortIndex)]
        )
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toJellyfinItem() }
    }

    public func saveJellyfinFolder(serverId: String, parentId: String, items: [JellyfinBaseItem]) {
        let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
            predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId }
        )
        for existing in (try? context.fetch(descriptor)) ?? [] {
            context.delete(existing)
        }
        for (idx, item) in items.enumerated() {
            context.insert(CachedJellyfinFolderEntity(serverId: serverId, parentId: parentId, item: item, sortIndex: idx))
        }
        try? context.save()
    }

    public func clearCachedJellyfinFolders(serverId: String? = nil) {
        let entities: [CachedJellyfinFolderEntity]
        if let serverId {
            let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
                predicate: #Predicate { $0.serverId == serverId }
            )
            entities = (try? context.fetch(descriptor)) ?? []
        } else {
            entities = (try? context.fetch(FetchDescriptor<CachedJellyfinFolderEntity>())) ?? []
        }
        for entity in entities { context.delete(entity) }
        try? context.save()
    }
}
