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
    /// Optional (lightweight-migration safe). See `MangaItem.jellyfinServerId`.
    public var jellyfinServerId: String?
    /// Optional (lightweight-migration safe). See `MangaItem.jellyfinUserId`.
    public var jellyfinUserId: String?
    /// Optional (lightweight-migration safe). See `MangaItem.remoteMissingSince`.
    public var remoteMissingSince: Date?
    /// Optional (lightweight-migration safe). `nil` = `0`. See `MangaItem.chapterProgress`.
    public var chapterProgress: Double?
    /// Optional (lightweight-migration safe). See `MangaItem.syncedProgressRatio`.
    public var syncedProgressRatio: Double?
    /// Optional (lightweight-migration safe). See `MangaItem.syncedPositionTicks`.
    public var syncedPositionTicks: Int64?
    /// Optional (lightweight-migration safe). See `MangaItem.remoteRunTimeTicks`.
    public var remoteRunTimeTicks: Int64?

    public init(from item: MangaItem, syncedAt: Date? = Date()) {
        id = item.id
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
        lastSyncedAt = syncedAt
        jellyfinServerId = item.jellyfinServerId
        jellyfinUserId = item.jellyfinUserId
        remoteMissingSince = item.remoteMissingSince
        chapterProgress = item.chapterProgress > 0 ? item.chapterProgress : nil
        syncedProgressRatio = item.syncedProgressRatio
        syncedPositionTicks = item.syncedPositionTicks
        remoteRunTimeTicks = item.remoteRunTimeTicks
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
        jellyfinServerId = item.jellyfinServerId
        jellyfinUserId = item.jellyfinUserId
        remoteMissingSince = item.remoteMissingSince
        chapterProgress = item.chapterProgress > 0 ? item.chapterProgress : nil
        syncedProgressRatio = item.syncedProgressRatio
        syncedPositionTicks = item.syncedPositionTicks
        remoteRunTimeTicks = item.remoteRunTimeTicks
        if let syncedAt {
            lastSyncedAt = syncedAt
        }
    }

    /// `true` when this row already stores exactly `item` (lets batch upserts skip unchanged rows so SwiftData
    /// does not mark every row dirty on each sync).
    public func matches(_ item: MangaItem) -> Bool {
        toMangaItem() == item
    }

    /// `nil` for rows written by a newer app version with an unknown source.
    public func toMangaItem() -> MangaItem? {
        guard let source = BookSource(rawValue: sourceRaw) else { return nil }
        return MangaItem(
            id: id,
            title: title,
            seriesName: seriesName,
            volumeNumber: volumeNumber,
            author: author,
            overview: overview,
            source: source,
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
            publicationYear: publicationYear,
            jellyfinServerId: jellyfinServerId,
            jellyfinUserId: jellyfinUserId,
            remoteMissingSince: remoteMissingSince,
            chapterProgress: chapterProgress ?? 0,
            syncedProgressRatio: syncedProgressRatio,
            syncedPositionTicks: syncedPositionTicks,
            remoteRunTimeTicks: remoteRunTimeTicks,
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
    /// Optional (lightweight-migration safe). See `ShioriBookmark.chapterProgress`.
    public var chapterProgress: Double?

    public init(from mark: ShioriBookmark) {
        id = mark.id
        bookId = mark.bookId
        bookTitle = mark.bookTitle
        pageIndex = mark.pageIndex
        totalPages = mark.totalPages
        chapterTitle = mark.chapterTitle
        note = mark.note
        ribbonColorRaw = mark.ribbonColor.rawValue
        createdAt = mark.createdAt
        updatedAt = mark.updatedAt
        chapterProgress = mark.chapterProgress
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
        chapterProgress = mark.chapterProgress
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
            updatedAt: updatedAt,
            chapterProgress: chapterProgress,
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
        id = entry.id
        bookId = entry.bookId
        bookTitle = entry.bookTitle
        pageIndex = entry.pageIndex
        totalPages = entry.totalPages
        readAt = entry.readAt
    }

    public func toEntry() -> ReadingHistoryEntry {
        ReadingHistoryEntry(
            id: id,
            bookId: bookId,
            bookTitle: bookTitle,
            pageIndex: pageIndex,
            totalPages: totalPages,
            readAt: readAt,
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
        id = shelf.id
        name = shelf.name
        iconName = shelf.iconName
        appearanceOverrideRaw = shelf.appearanceOverride?.rawValue
        self.sortOrder = sortOrder
        createdAt = shelf.createdAt
    }

    public func toShelf() -> CustomShelf {
        CustomShelf(
            id: id,
            name: name,
            iconName: iconName,
            appearanceOverride: appearanceOverrideRaw.flatMap(ShelfAppearance.init(rawValue:)),
            createdAt: createdAt,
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
        cacheKey = "\(serverId)::\(parentId)::\(item.id)"
        self.serverId = serverId
        self.parentId = parentId
        itemId = item.id
        name = item.name
        itemType = item.type
        collectionType = item.collectionType
        isFolder = item.isDirectory
        primaryImageTag = item.primaryImageTag
        path = item.path
        self.sortIndex = sortIndex
        lastSyncedAt = Date()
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
            imageTags: primaryImageTag.map { ["Primary": $0] },
        )
    }
}
