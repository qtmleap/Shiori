import Foundation
import SwiftData

/// The database of the released version: five entities, no accounts, no outbox.
/// Copied declaration by declaration; every column has a value, optional ones too. Never edit it to follow the app.
enum FiveEntitySchema: LegacySchemaFixture {
    static let models: [any PersistentModel.Type] = [
        CachedBookEntity.self,
        CachedBookmarkEntity.self,
        CachedReadingHistoryEntity.self,
        CachedCustomShelfEntity.self,
        CachedJellyfinFolderEntity.self,
    ]

    static func makeRows(key: String) -> [any PersistentModel] {
        [
            CachedBookEntity(key: key),
            CachedBookmarkEntity(key: key),
            CachedReadingHistoryEntity(key: key),
            CachedCustomShelfEntity(key: key),
            CachedJellyfinFolderEntity(key: key),
        ]
    }

    @Model
    final class CachedBookEntity {
        @Attribute(.unique) var id: String
        var title: String
        var seriesName: String?
        var volumeNumber: Double?
        var author: String?
        var overview: String?
        var sourceRaw: String
        var jellyfinItemId: String?
        var jellyfinParentId: String?
        var primaryImageTag: String?
        var serverURL: String?
        var localFileName: String?
        var fileExtension: String
        var fileSizeBytes: Int64?
        var optimizedQualityRaw: String?
        var currentPage: Int
        var totalPages: Int
        var isCompleted: Bool
        var isFavorite: Bool
        var lastReadDate: Date?
        var dateAdded: Date
        var preferredDirectionRaw: String?
        var singleCoverOverride: Bool?
        var spreadShiftOverride: Bool?
        var preferredSpreadModeRaw: String?
        var preferredVerticalMode: Bool?
        var preferredMarginCrop: Bool?
        var shelfIds: [String]
        var tags: [String]
        var genres: [String]
        var publicationYear: Int?
        var lastSyncedAt: Date?

        init(key: String) {
            id = key
            title = "title"
            seriesName = "seriesName"
            volumeNumber = 2.5
            author = "author"
            overview = "overview"
            sourceRaw = "jellyfin"
            jellyfinItemId = "jellyfinItemId"
            jellyfinParentId = "jellyfinParentId"
            primaryImageTag = "primaryImageTag"
            serverURL = "http://jf.local:8096"
            localFileName = "localFileName"
            fileExtension = "fileExtension"
            fileSizeBytes = 9_000_000_000
            optimizedQualityRaw = "high"
            currentPage = 7
            totalPages = 7
            isCompleted = true
            isFavorite = true
            lastReadDate = LegacySchemaDate.value
            dateAdded = LegacySchemaDate.value
            preferredDirectionRaw = "ltr"
            singleCoverOverride = true
            spreadShiftOverride = true
            preferredSpreadModeRaw = "double"
            preferredVerticalMode = true
            preferredMarginCrop = true
            shelfIds = ["shelfIds", "b"]
            tags = ["tags", "b"]
            genres = ["genres", "b"]
            publicationYear = 7
            lastSyncedAt = LegacySchemaDate.value
        }
    }

    @Model
    final class CachedBookmarkEntity {
        @Attribute(.unique) var id: String
        var bookId: String
        var bookTitle: String
        var pageIndex: Int
        var totalPages: Int
        var chapterTitle: String?
        var note: String
        var ribbonColorRaw: String
        var createdAt: Date
        var updatedAt: Date

        init(key: String) {
            id = key
            bookId = key
            bookTitle = "bookTitle"
            pageIndex = 7
            totalPages = 7
            chapterTitle = "chapterTitle"
            note = "note"
            ribbonColorRaw = "indigo"
            createdAt = LegacySchemaDate.value
            updatedAt = LegacySchemaDate.value
        }
    }

    @Model
    final class CachedReadingHistoryEntity {
        @Attribute(.unique) var id: String
        var bookId: String
        var bookTitle: String
        var pageIndex: Int
        var totalPages: Int
        var readAt: Date

        init(key: String) {
            id = key
            bookId = key
            bookTitle = "bookTitle"
            pageIndex = 7
            totalPages = 7
            readAt = LegacySchemaDate.value
        }
    }

    @Model
    final class CachedCustomShelfEntity {
        @Attribute(.unique) var id: String
        var name: String
        var iconName: String
        var appearanceOverrideRaw: String?
        var sortOrder: Int
        var createdAt: Date

        init(key: String) {
            id = key
            name = "name"
            iconName = "iconName"
            appearanceOverrideRaw = "walnut"
            sortOrder = 7
            createdAt = LegacySchemaDate.value
        }
    }

    @Model
    final class CachedJellyfinFolderEntity {
        @Attribute(.unique) var cacheKey: String
        var serverId: String
        var parentId: String
        var itemId: String
        var name: String
        var itemType: String?
        var collectionType: String?
        var isFolder: Bool
        var primaryImageTag: String?
        var path: String?
        var sortIndex: Int
        var lastSyncedAt: Date

        init(key: String) {
            cacheKey = key
            serverId = "serverId"
            parentId = "parentId"
            itemId = "itemId"
            name = "name"
            itemType = "itemType"
            collectionType = "collectionType"
            isFolder = true
            primaryImageTag = "primaryImageTag"
            path = "path"
            sortIndex = 7
            lastSyncedAt = LegacySchemaDate.value
        }
    }
}
