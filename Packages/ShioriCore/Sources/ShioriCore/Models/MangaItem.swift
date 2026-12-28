import Foundation

public enum BookSource: String, Codable, Hashable, Sendable {
    case jellyfin
    case local
    case sample
}

public enum DownloadState: Equatable, Hashable, Sendable {
    case notDownloaded
    case downloading(progress: Double)
    case downloaded
    case failed(String)

    public var isDownloaded: Bool {
        if case .downloaded = self {
            return true
        }
        return false
    }
}

public struct MangaItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var seriesName: String?
    public var volumeNumber: Double?
    public var author: String?
    public var overview: String?
    public var source: BookSource

    public var jellyfinItemId: String?
    public var jellyfinParentId: String?
    public var primaryImageTag: String?
    public var serverURL: String?

    public var localFileName: String?
    public var fileExtension: String
    public var fileSizeBytes: Int64?
    /// Optimization tier already applied to the local EPUB file (`nil` = original / unoptimized).
    public var optimizedQuality: DownloadQuality?

    public var currentPage: Int
    public var totalPages: Int
    public var isCompleted: Bool
    public var isFavorite: Bool
    public var lastReadDate: Date?
    public var dateAdded: Date

    public var preferredDirection: ReadingDirection?
    public var singleCoverOverride: Bool?
    public var spreadShiftOverride: Bool?
    /// Per-book spread (single/double/auto) override; `nil` follows the global `ReaderSettings.spreadMode`.
    public var preferredSpreadMode: SpreadMode?
    /// Per-book vertical-scroll (webtoon) override; `true` = vertical scroll, `false` = paged, `nil` = global `layoutMode`.
    public var preferredVerticalMode: Bool?
    /// Per-book margin-crop override; `nil` follows the global `ReaderSettings.marginCropEnabled`.
    public var preferredMarginCrop: Bool?

    public var shelfIds: [String]
    public var tags: [String]
    public var genres: [String]
    public var publicationYear: Int?

    /// Stable Jellyfin server ID this row was last reconciled against (`nil` for legacy / non-Jellyfin rows).
    public var jellyfinServerId: String?
    /// Jellyfin user (account) ID this row was last reconciled for (`nil` for legacy / non-Jellyfin rows).
    public var jellyfinUserId: String?
    /// Set when a verified full Jellyfin snapshot no longer contains this remote-only book. Such rows are kept
    /// in the database (progress, shelves, bookmarks, history intact) but hidden from the active catalog, and are
    /// revived when the item reappears on the server. `nil` = active.
    public var remoteMissingSince: Date?

    /// Position within the current text chapter (`0 ... 1`); always `0` for image books.
    public var chapterProgress: Double
    /// Remote progress ratio pulled before the page count was known (see `resolveSyncedProgressIfNeeded`).
    public var syncedProgressRatio: Double?
    /// Remote `PlaybackPositionTicks` pulled before the page count was known.
    public var syncedPositionTicks: Int64?
    /// Server-reported `RunTimeTicks`, kept so pushes use the same scale as the server.
    public var remoteRunTimeTicks: Int64?

    public init(
        id: String = UUID().uuidString,
        title: String,
        seriesName: String? = nil,
        volumeNumber: Double? = nil,
        author: String? = nil,
        overview: String? = nil,
        source: BookSource = .local,
        jellyfinItemId: String? = nil,
        jellyfinParentId: String? = nil,
        primaryImageTag: String? = nil,
        serverURL: String? = nil,
        localFileName: String? = nil,
        fileExtension: String = "epub",
        fileSizeBytes: Int64? = nil,
        optimizedQuality: DownloadQuality? = nil,
        currentPage: Int = 0,
        totalPages: Int = 0,
        isCompleted: Bool = false,
        isFavorite: Bool = false,
        lastReadDate: Date? = nil,
        dateAdded: Date = Date(),
        preferredDirection: ReadingDirection? = nil,
        singleCoverOverride: Bool? = nil,
        spreadShiftOverride: Bool? = nil,
        preferredSpreadMode: SpreadMode? = nil,
        preferredVerticalMode: Bool? = nil,
        preferredMarginCrop: Bool? = nil,
        shelfIds: [String] = [],
        tags: [String] = [],
        genres: [String] = [],
        publicationYear: Int? = nil,
        jellyfinServerId: String? = nil,
        jellyfinUserId: String? = nil,
        remoteMissingSince: Date? = nil,
        chapterProgress: Double = 0,
        syncedProgressRatio: Double? = nil,
        syncedPositionTicks: Int64? = nil,
        remoteRunTimeTicks: Int64? = nil,
    ) {
        self.id = id
        self.title = title
        self.seriesName = seriesName
        self.volumeNumber = volumeNumber
        self.author = author
        self.overview = overview
        self.source = source
        self.jellyfinItemId = jellyfinItemId
        self.jellyfinParentId = jellyfinParentId
        self.primaryImageTag = primaryImageTag
        self.serverURL = serverURL
        self.localFileName = localFileName
        self.fileExtension = fileExtension
        self.fileSizeBytes = fileSizeBytes
        self.optimizedQuality = optimizedQuality
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.isCompleted = isCompleted
        self.isFavorite = isFavorite
        self.lastReadDate = lastReadDate
        self.dateAdded = dateAdded
        self.preferredDirection = preferredDirection
        self.singleCoverOverride = singleCoverOverride
        self.spreadShiftOverride = spreadShiftOverride
        self.preferredSpreadMode = preferredSpreadMode
        self.preferredVerticalMode = preferredVerticalMode
        self.preferredMarginCrop = preferredMarginCrop
        self.shelfIds = shelfIds
        self.tags = tags
        self.genres = genres
        self.publicationYear = publicationYear
        self.jellyfinServerId = jellyfinServerId
        self.jellyfinUserId = jellyfinUserId
        self.remoteMissingSince = remoteMissingSince
        self.chapterProgress = chapterProgress
        self.syncedProgressRatio = syncedProgressRatio
        self.syncedPositionTicks = syncedPositionTicks
        self.remoteRunTimeTicks = remoteRunTimeTicks
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, seriesName, volumeNumber, author, overview, source
        case jellyfinItemId, jellyfinParentId, primaryImageTag, serverURL
        case localFileName, fileExtension, fileSizeBytes, optimizedQuality
        case currentPage, totalPages, isCompleted, isFavorite, lastReadDate, dateAdded
        case preferredDirection, singleCoverOverride, spreadShiftOverride
        case preferredSpreadMode, preferredVerticalMode, preferredMarginCrop
        case shelfIds, tags, genres, publicationYear
        case jellyfinServerId, jellyfinUserId, remoteMissingSince
        case chapterProgress, syncedProgressRatio, syncedPositionTicks, remoteRunTimeTicks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        seriesName = try container.decodeIfPresent(String.self, forKey: .seriesName)
        volumeNumber = try container.decodeIfPresent(Double.self, forKey: .volumeNumber)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        source = try container.decodeIfPresent(BookSource.self, forKey: .source) ?? .local
        jellyfinItemId = try container.decodeIfPresent(String.self, forKey: .jellyfinItemId)
        jellyfinParentId = try container.decodeIfPresent(String.self, forKey: .jellyfinParentId)
        primaryImageTag = try container.decodeIfPresent(String.self, forKey: .primaryImageTag)
        serverURL = try container.decodeIfPresent(String.self, forKey: .serverURL)
        localFileName = try container.decodeIfPresent(String.self, forKey: .localFileName)
        fileExtension = try container.decodeIfPresent(String.self, forKey: .fileExtension) ?? "epub"
        fileSizeBytes = try container.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        optimizedQuality = try container.decodeIfPresent(DownloadQuality.self, forKey: .optimizedQuality)
        currentPage = try container.decodeIfPresent(Int.self, forKey: .currentPage) ?? 0
        totalPages = try container.decodeIfPresent(Int.self, forKey: .totalPages) ?? 0
        isCompleted = try container.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        lastReadDate = try container.decodeIfPresent(Date.self, forKey: .lastReadDate)
        dateAdded = try container.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
        preferredDirection = try container.decodeIfPresent(ReadingDirection.self, forKey: .preferredDirection)
        singleCoverOverride = try container.decodeIfPresent(Bool.self, forKey: .singleCoverOverride)
        spreadShiftOverride = try container.decodeIfPresent(Bool.self, forKey: .spreadShiftOverride)
        preferredSpreadMode = try container.decodeIfPresent(SpreadMode.self, forKey: .preferredSpreadMode)
        preferredVerticalMode = try container.decodeIfPresent(Bool.self, forKey: .preferredVerticalMode)
        preferredMarginCrop = try container.decodeIfPresent(Bool.self, forKey: .preferredMarginCrop)
        shelfIds = try container.decodeIfPresent([String].self, forKey: .shelfIds) ?? []
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        publicationYear = try container.decodeIfPresent(Int.self, forKey: .publicationYear)
        jellyfinServerId = try container.decodeIfPresent(String.self, forKey: .jellyfinServerId)
        jellyfinUserId = try container.decodeIfPresent(String.self, forKey: .jellyfinUserId)
        remoteMissingSince = try container.decodeIfPresent(Date.self, forKey: .remoteMissingSince)
        chapterProgress = try container.decodeIfPresent(Double.self, forKey: .chapterProgress) ?? 0
        syncedProgressRatio = try container.decodeIfPresent(Double.self, forKey: .syncedProgressRatio)
        syncedPositionTicks = try container.decodeIfPresent(Int64.self, forKey: .syncedPositionTicks)
        remoteRunTimeTicks = try container.decodeIfPresent(Int64.self, forKey: .remoteRunTimeTicks)
    }

    /// `true` when this book's local file has already been optimized (HEIC/resized).
    public var isOptimized: Bool {
        (optimizedQuality?.compressionRank ?? 0) > 0
    }

    /// `true` when optimizing this book at `target` would apply a strictly stronger compression tier.
    public func needsOptimization(for target: DownloadQuality) -> Bool {
        target != .original && (optimizedQuality?.compressionRank ?? 0) < target.compressionRank
    }

    public var progress: Double {
        ReadingProgressMath.progressRatio(ReadingProgressSnapshot(
            currentPage: currentPage,
            totalPages: totalPages,
            chapterProgress: chapterProgress,
            isCompleted: isCompleted,
            syncedProgressRatio: syncedProgressRatio,
            isUnread: isUnread,
        ))
    }

    public var isUnread: Bool {
        currentPage == 0 && chapterProgress <= 0 &&
            (syncedPositionTicks ?? 0) <= 0 && (syncedProgressRatio ?? 0) <= 0 &&
            !isCompleted && lastReadDate == nil
    }

    public var isReading: Bool {
        !isUnread && !isCompleted
    }

    /// Applies the page count and turns a remote position pulled before it was known into a local one (unless local
    /// progress already exists). Does nothing while `totalPages` is still unknown, so the remote position is kept.
    /// `isImageBook` must be `true` only for books without any text page (`EPUBDocument.isImageOnly`): it discards
    /// `chapterProgress`.
    public mutating func resolveSyncedProgressIfNeeded(totalPages: Int, isImageBook: Bool) {
        guard totalPages > 0 else { return }
        self.totalPages = totalPages
        if !isCompleted, currentPage == 0, chapterProgress <= 0,
           let position = ReadingProgressMath.resolvePosition(SyncedPositionInput(
               ticks: syncedPositionTicks,
               runTimeTicks: remoteRunTimeTicks,
               fallbackRatio: syncedProgressRatio,
               fileExtension: fileExtension,
               totalPages: totalPages,
               isImageBook: isImageBook,
           ))
        {
            currentPage = position.currentPage
            chapterProgress = position.chapterProgress
        }
        if isImageBook {
            chapterProgress = 0
        }
        syncedPositionTicks = nil
        syncedProgressRatio = nil
    }

    /// Clean display title without trailing publisher/edition/bonus brackets
    /// e.g. "ゆるキャン△ ６巻【Amazon.co.jp限定...】 (まんがタイムKRコミックス)" -> "ゆるキャン△ ６巻"
    public var displayTitle: String {
        Self.stripPublisherSuffixes(from: title)
    }

    public var displaySeriesName: String {
        if let series = seriesName?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
            return Self.inferSeriesName(from: series)
        }
        return Self.inferSeriesName(from: title)
    }

    /// Clean list of individual author names (splits co-authors, strips parenthetical notes,
    /// normalizes NFD/full-width Latin, and rejects polluted book/magazine titles).
    public var normalizedAuthors: [String] {
        Self.parseAuthors(from: author, bookTitle: title)
    }

    /// Comma-joined cleaned author string for display, or `nil` when no valid author exists.
    public var displayAuthor: String? {
        let authors = normalizedAuthors
        return authors.isEmpty ? nil : authors.joined(separator: ", ")
    }
}
