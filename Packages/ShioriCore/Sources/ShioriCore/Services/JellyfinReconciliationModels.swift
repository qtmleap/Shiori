import Foundation

/// Authoritative server-owned metadata for one remote Jellyfin item.
///
/// `apply(to:)` overwrites every server-owned field (so stale tags / genres / parent / overview / extension are
/// removed) but never touches local file fields, shelves or per-book reader options. Favorite and progress follow the
/// server only when they are not protected by a local edit; see `applyRemoteProgress` for which side wins.
public struct RemoteBookPatch: Sendable, Hashable {
    public let bookId: String
    public let jellyfinItemId: String
    public let jellyfinServerId: String?
    public let jellyfinUserId: String?
    public let serverURL: String
    public let title: String
    public let seriesName: String
    public let volumeNumber: Double?
    public let author: String?
    public let overview: String?
    public let jellyfinParentId: String?
    public let primaryImageTag: String?
    public let fileExtension: String
    public let tags: [String]
    public let genres: [String]
    public let publicationYear: Int?
    public let dateCreated: Date?
    /// Decoded when applied, because comic positions depend on the row's page count.
    public let remoteUserData: JellyfinUserData?
    public let remoteLastPlayedDate: Date?
    public let remoteRunTimeTicks: Int64?

    /// `protectedFields`: user data with a local edit this snapshot may predate; left as it is.
    public func apply(to book: inout MangaItem, protectedFields: Set<RemoteMutationField> = []) {
        book.title = title
        book.seriesName = seriesName
        book.volumeNumber = volumeNumber
        book.author = author
        book.overview = overview
        book.jellyfinItemId = jellyfinItemId
        book.jellyfinParentId = jellyfinParentId
        book.primaryImageTag = primaryImageTag
        book.serverURL = serverURL
        book.jellyfinServerId = jellyfinServerId
        book.jellyfinUserId = jellyfinUserId
        book.fileExtension = fileExtension
        book.tags = tags
        book.genres = genres
        book.publicationYear = publicationYear
        if let dateCreated {
            book.dateAdded = dateCreated
        }
        book.remoteMissingSince = nil
        if let remoteRunTimeTicks, remoteRunTimeTicks > 0 {
            book.remoteRunTimeTicks = remoteRunTimeTicks
        }
        if !protectedFields.contains(.favorite), let isFavorite = remoteUserData?.isFavorite {
            book.isFavorite = isFavorite
        }
        if !protectedFields.contains(.progress) {
            Self.applyRemoteProgress(to: &book, userData: remoteUserData, lastPlayedDate: remoteLastPlayedDate)
        }
    }

    /// A brand-new catalog row for this remote item, with the server's reading position if it has one.
    public func makeBook(now: Date) -> MangaItem {
        var book = MangaItem(
            id: bookId,
            title: title,
            source: .jellyfin,
            fileExtension: fileExtension,
            dateAdded: dateCreated ?? now,
        )
        apply(to: &book)
        return book
    }
}

// MARK: - Remote Progress

/// What `RemoteBookPatch.applyRemoteProgress` did with the server's reading state.
enum RemoteProgressAdoption: Equatable {
    /// The book now has the server's state.
    case adopted
    /// The book already had the server's state (at most its date was refreshed).
    case equivalent
    /// Nothing was taken over: the server state holds no usable position, or the local one takes precedence.
    case unusable
}

extension RemoteBookPatch {
    /// Server and device clocks / date precision may differ by this much before one side counts as newer.
    private static let dateTolerance: TimeInterval = 1

    /// Adopts the server's reading state when it is newer than (or unknown to) `book`. No server progress never
    /// erases local progress, and an undated server state never gets a made-up `lastReadDate`.
    @discardableResult
    static func applyRemoteProgress(
        to book: inout MangaItem,
        userData: JellyfinUserData?,
        lastPlayedDate: Date?,
    ) -> RemoteProgressAdoption {
        let decoded = ReadingProgressMath.decodeJellyfinProgress(
            userData: userData,
            fileExtension: book.fileExtension,
            runTimeTicks: book.remoteRunTimeTicks,
            totalPages: book.totalPages,
        )
        switch decoded {
            case .none:
                return .unusable
            case .completed:
                return adoptCompletion(on: &book, lastPlayedDate: lastPlayedDate)
            case .ratio, .pageIndex:
                let ticks = userData?.playbackPositionTicks
                guard shouldAdopt(decoded, ticks: ticks, lastPlayedDate: lastPlayedDate, over: book) else {
                    return .unusable
                }
                book.isCompleted = false
                if let lastPlayedDate {
                    book.lastReadDate = lastPlayedDate
                }
                setPosition(of: &book, to: decoded, ticks: ticks)
                return .adopted
        }
    }

    private static func adoptCompletion(on book: inout MangaItem, lastPlayedDate: Date?) -> RemoteProgressAdoption {
        if book.isCompleted {
            if let lastPlayedDate, lastPlayedDate > (book.lastReadDate ?? .distantPast) {
                book.lastReadDate = lastPlayedDate
            }
            return .equivalent
        }
        if let lastPlayedDate {
            let localDate = book.lastReadDate ?? .distantPast
            guard lastPlayedDate >= localDate.addingTimeInterval(-dateTolerance) else { return .unusable }
            book.lastReadDate = max(localDate, lastPlayedDate)
        } else {
            // Undated: cannot be ordered against local reading, so only an untouched book adopts it.
            guard book.isUnread else { return .unusable }
        }
        book.isCompleted = true
        book.syncedPositionTicks = nil
        book.syncedProgressRatio = nil
        return .adopted
    }

    private static func shouldAdopt(
        _ remote: JellyfinDecodedProgress,
        ticks: Int64?,
        lastPlayedDate: Date?,
        over book: MangaItem,
    ) -> Bool {
        if book.isUnread {
            return true
        }
        switch (lastPlayedDate, book.lastReadDate) {
            case let (remoteDate?, localDate?):
                return remoteDate > localDate.addingTimeInterval(dateTolerance)
            case (_?, nil):
                return !book.isCompleted
            case (nil, _?):
                return false
            case (nil, nil):
                return !book.isCompleted && isAhead(remote, ticks: ticks, of: book)
        }
    }

    private static func isAhead(_ remote: JellyfinDecodedProgress, ticks: Int64?, of book: MangaItem) -> Bool {
        switch remote {
            case let .ratio(ratio):
                ratio > book.progress + 1e-4
            case let .pageIndex(page):
                book.totalPages > 0 ? page > book.currentPage : (ticks ?? 0) > (book.syncedPositionTicks ?? 0)
            case .none, .completed:
                false
        }
    }

    /// Without a page count the raw position is stored and resolved later (`resolveSyncedProgressIfNeeded`).
    private static func setPosition(of book: inout MangaItem, to remote: JellyfinDecodedProgress, ticks: Int64?) {
        guard book.totalPages > 0 else {
            book.currentPage = 0
            book.chapterProgress = 0
            book.syncedPositionTicks = ticks
            if case let .ratio(ratio) = remote {
                if abs((book.syncedProgressRatio ?? -1) - ratio) > 1e-6 {
                    book.syncedProgressRatio = ratio
                }
            } else {
                book.syncedProgressRatio = nil
            }
            return
        }
        if case let .ratio(ratio) = remote {
            (book.currentPage, book.chapterProgress) = ReadingProgressMath.position(
                forRatio: ratio,
                totalPages: book.totalPages,
                scale: book.remoteRunTimeTicks ?? ReadingProgressMath.epubDefaultRunTimeTicks,
                preserveChapterFraction: JellyfinBookTickFormat.forExtension(book.fileExtension) == .epubFraction,
            )
        } else if case let .pageIndex(page) = remote {
            book.currentPage = min(page, book.totalPages - 1)
            book.chapterProgress = 0
        }
        book.syncedPositionTicks = nil
        book.syncedProgressRatio = nil
    }
}

/// One planned refresh of an active catalog row.
public struct PlannedBookUpdate: Sendable {
    public let bookId: String
    public let patch: RemoteBookPatch
    /// The row as planned from the snapshot (used to decide whether `derived` still applies to the live row).
    public let plannedAfter: MangaItem
    public let derived: BookDerived
}

/// Pure result of `LibrarySyncPlanner.reconcile`. Every entry is re-validated against live state when applied.
public struct JellyfinReconciliationPlan: Sendable {
    public var updates: [PlannedBookUpdate] = []
    /// Hidden rows that reappeared remotely (keyed by book ID), revived with their progress intact.
    public var restorations: [(bookId: String, patch: RemoteBookPatch)] = []
    public var insertions: [(book: MangaItem, derived: BookDerived)] = []
    /// Owned active rows missing from the snapshot (protection is re-checked live before hiding).
    public var hideCandidates: [String] = []
    /// Remote item IDs skipped because they resolved to a row this scope must not touch (or were duplicated).
    public var collisions: [String] = []
    public var remoteCount: Int = 0
    /// IDs of all items in the snapshot, whatever became of them.
    public var presentRemoteItemIds: Set<String> = []
    /// Whether unstamped rows belong to the scope (see `JellyfinLibraryScope.owns`).
    var verifiedLegacyOwner: JellyfinLibraryScope?

    public init() {}
}

/// What a verified reconciliation actually changed.
public struct JellyfinReconciliationSummary: Sendable, Equatable {
    public var remoteCount = 0
    public var updated = 0
    public var inserted = 0
    public var restored = 0
    public var hidden = 0
    /// Missing rows kept visible because they have a local file or an in-flight download / compression.
    public var keptLocal = 0
    public var collisions = 0

    public init() {}
}

/// Result of one Jellyfin library sync / reconciliation attempt.
public enum JellyfinSyncOutcome: Sendable, Equatable {
    /// The library matches the server and every local edit that could be sent has arrived there.
    case completed(JellyfinReconciliationSummary)
    /// The library was updated from the server, but `failedOutboundCount` local edits did not get there: refused, held
    /// back after an earlier refusal or conflict, or not sent because of another failure. They stay queued. `message` is
    /// the reason of the first one.
    case partialSyncFailure(failedOutboundCount: Int, message: String)
    /// Another sync already holds the shared `isSyncingJellyfin` flag; nothing was done.
    case alreadyRunning
    case notConnected
    /// The task was cancelled before any mutation; the library is unchanged.
    case cancelled
    /// The active server / account changed mid-sync; the library is unchanged.
    case sessionChanged
    /// The remote listing could not be fetched completely; the library is unchanged.
    case failed(String)
}
