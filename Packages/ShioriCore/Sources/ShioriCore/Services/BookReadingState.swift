import Foundation
import Observation

/// Live, per-book reading state — the single source of truth for progress and per-book reader options.
///
/// A view that reads `state.currentPage` is invalidated only when *this* book's state changes.
/// Catalog snapshots (`MangaSeriesGroup.books`) may carry stale copies of these values; always prefer this object
/// (or `LibraryStore.book(id:)`, which returns the live item) for progress UI and reader resume position.
@Observable
@MainActor
public final class BookReadingState: Identifiable {
    public let id: String
    public internal(set) var currentPage: Int
    public internal(set) var totalPages: Int
    public internal(set) var lastReadDate: Date?
    public internal(set) var isCompleted: Bool
    public internal(set) var isFavorite: Bool
    public internal(set) var preferredDirection: ReadingDirection?
    public internal(set) var singleCoverOverride: Bool?
    public internal(set) var spreadShiftOverride: Bool?
    public internal(set) var preferredSpreadMode: SpreadMode?
    public internal(set) var preferredVerticalMode: Bool?
    public internal(set) var preferredMarginCrop: Bool?
    public internal(set) var chapterProgress: Double
    public internal(set) var syncedProgressRatio: Double?
    public internal(set) var syncedPositionTicks: Int64?
    public internal(set) var remoteRunTimeTicks: Int64?
    /// Ribbon color of the lowest-page bookmark of this book (`nil` = no bookmarks). Use for cover ribbons.
    public internal(set) var bookmarkColor: BookmarkRibbonColor?

    public init(book: MangaItem) {
        id = book.id
        currentPage = book.currentPage
        totalPages = book.totalPages
        lastReadDate = book.lastReadDate
        isCompleted = book.isCompleted
        isFavorite = book.isFavorite
        preferredDirection = book.preferredDirection
        singleCoverOverride = book.singleCoverOverride
        spreadShiftOverride = book.spreadShiftOverride
        preferredSpreadMode = book.preferredSpreadMode
        preferredVerticalMode = book.preferredVerticalMode
        preferredMarginCrop = book.preferredMarginCrop
        chapterProgress = book.chapterProgress
        syncedProgressRatio = book.syncedProgressRatio
        syncedPositionTicks = book.syncedPositionTicks
        remoteRunTimeTicks = book.remoteRunTimeTicks
        bookmarkColor = nil
    }

    public var bookId: String {
        id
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

    /// Copies reading-state fields from `book`, assigning only values that actually changed.
    func apply(_ book: MangaItem) { // swiftlint:disable:this cyclomatic_complexity
        if currentPage != book.currentPage {
            currentPage = book.currentPage
        }
        if totalPages != book.totalPages {
            totalPages = book.totalPages
        }
        if lastReadDate != book.lastReadDate {
            lastReadDate = book.lastReadDate
        }
        if isCompleted != book.isCompleted {
            isCompleted = book.isCompleted
        }
        if isFavorite != book.isFavorite {
            isFavorite = book.isFavorite
        }
        if preferredDirection != book.preferredDirection {
            preferredDirection = book.preferredDirection
        }
        if singleCoverOverride != book.singleCoverOverride {
            singleCoverOverride = book.singleCoverOverride
        }
        if spreadShiftOverride != book.spreadShiftOverride {
            spreadShiftOverride = book.spreadShiftOverride
        }
        if preferredSpreadMode != book.preferredSpreadMode {
            preferredSpreadMode = book.preferredSpreadMode
        }
        if preferredVerticalMode != book.preferredVerticalMode {
            preferredVerticalMode = book.preferredVerticalMode
        }
        if preferredMarginCrop != book.preferredMarginCrop {
            preferredMarginCrop = book.preferredMarginCrop
        }
        if chapterProgress != book.chapterProgress {
            chapterProgress = book.chapterProgress
        }
        if syncedProgressRatio != book.syncedProgressRatio {
            syncedProgressRatio = book.syncedProgressRatio
        }
        if syncedPositionTicks != book.syncedPositionTicks {
            syncedPositionTicks = book.syncedPositionTicks
        }
        if remoteRunTimeTicks != book.remoteRunTimeTicks {
            remoteRunTimeTicks = book.remoteRunTimeTicks
        }
    }

    /// Writes this state's reading fields into `book`.
    public func merge(into book: inout MangaItem) {
        book.currentPage = currentPage
        book.totalPages = totalPages
        book.lastReadDate = lastReadDate
        book.isCompleted = isCompleted
        book.isFavorite = isFavorite
        book.preferredDirection = preferredDirection
        book.singleCoverOverride = singleCoverOverride
        book.spreadShiftOverride = spreadShiftOverride
        book.preferredSpreadMode = preferredSpreadMode
        book.preferredVerticalMode = preferredVerticalMode
        book.preferredMarginCrop = preferredMarginCrop
        book.chapterProgress = chapterProgress
        book.syncedProgressRatio = syncedProgressRatio
        book.syncedPositionTicks = syncedPositionTicks
        book.remoteRunTimeTicks = remoteRunTimeTicks
    }
}
