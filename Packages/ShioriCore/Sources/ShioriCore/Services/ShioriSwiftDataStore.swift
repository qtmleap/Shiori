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

    public var currentPage: Int
    public var totalPages: Int
    public var isCompleted: Bool
    public var isFavorite: Bool
    public var lastReadDate: Date?
    public var dateAdded: Date

    public var preferredDirectionRaw: String?
    public var singleCoverOverride: Bool?
    public var spreadShiftOverride: Bool?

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
        self.currentPage = item.currentPage
        self.totalPages = item.totalPages
        self.isCompleted = item.isCompleted
        self.isFavorite = item.isFavorite
        self.lastReadDate = item.lastReadDate
        self.dateAdded = item.dateAdded
        self.preferredDirectionRaw = item.preferredDirection?.rawValue
        self.singleCoverOverride = item.singleCoverOverride
        self.spreadShiftOverride = item.spreadShiftOverride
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
        currentPage = item.currentPage
        totalPages = item.totalPages
        isCompleted = item.isCompleted
        isFavorite = item.isFavorite
        lastReadDate = item.lastReadDate
        dateAdded = item.dateAdded
        preferredDirectionRaw = item.preferredDirection?.rawValue
        singleCoverOverride = item.singleCoverOverride
        spreadShiftOverride = item.spreadShiftOverride
        shelfIds = item.shelfIds
        tags = item.tags
        genres = item.genres
        publicationYear = item.publicationYear
        if let syncedAt {
            lastSyncedAt = syncedAt
        }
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
            currentPage: currentPage,
            totalPages: totalPages,
            isCompleted: isCompleted,
            isFavorite: isFavorite,
            lastReadDate: lastReadDate,
            dateAdded: dateAdded,
            preferredDirection: preferredDirectionRaw.flatMap(ReadingDirection.init(rawValue:)),
            singleCoverOverride: singleCoverOverride,
            spreadShiftOverride: spreadShiftOverride,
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

/// SwiftData-backed local cache & persistence engine for all remote Jellyfin metadata, books, bookmarks, shelves, and folders.
@MainActor
public final class ShioriSwiftDataStore {
    public let container: ModelContainer
    private let context: ModelContext

    public init(inMemory: Bool = false) throws {
        let schema = Schema([
            CachedBookEntity.self,
            CachedBookmarkEntity.self,
            CachedReadingHistoryEntity.self,
            CachedCustomShelfEntity.self,
            CachedJellyfinFolderEntity.self
        ])
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        } else {
            config = ModelConfiguration("ShioriStore", schema: schema, isStoredInMemoryOnly: false)
        }
        self.container = try ModelContainer(for: schema, configurations: [config])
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
        let targetId = item.id
        let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == targetId })
        if let existing = try? context.fetch(descriptor).first {
            existing.update(from: item)
        } else {
            context.insert(CachedBookEntity(from: item))
        }
        try? context.save()
    }

    public func upsertBooksBatch(_ items: [MangaItem]) {
        let existingEntities = (try? context.fetch(FetchDescriptor<CachedBookEntity>())) ?? []
        var byId: [String: CachedBookEntity] = Dictionary(uniqueKeysWithValues: existingEntities.map { ($0.id, $0) })
        let now = Date()

        for item in items {
            if let existing = byId[item.id] {
                existing.update(from: item, syncedAt: now)
            } else {
                let entity = CachedBookEntity(from: item, syncedAt: now)
                context.insert(entity)
                byId[item.id] = entity
            }
        }
        try? context.save()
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
