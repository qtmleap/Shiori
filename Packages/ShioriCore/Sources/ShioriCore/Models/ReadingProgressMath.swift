import Foundation

/// How a book's position is encoded in Jellyfin's `PlaybackPositionTicks`.
public enum JellyfinBookTickFormat: String, Codable, Hashable, Sendable {
    /// EPUB / reflowable / generic books: fraction of `RunTimeTicks` (default `10_000_000` = 1s in .NET ticks).
    case epubFraction
    /// Comics & PDFs (`cbz`, `cbr`, `cb7`, `cbt`, `zip`, `pdf`): `pageIndex * 10_000`.
    case comicPageIndex

    public static func forExtension(_ fileExtension: String) -> Self {
        switch fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "cbz", "cbr", "cb7", "cbt", "zip", "pdf":
                .comicPageIndex
            default:
                .epubFraction
        }
    }
}

public enum JellyfinDecodedProgress: Hashable, Sendable {
    case none
    case completed
    case ratio(Double)
    case pageIndex(Int)
}

public struct ReadingProgressSnapshot: Hashable, Sendable {
    public var currentPage: Int
    public var totalPages: Int
    public var chapterProgress: Double
    public var isCompleted: Bool
    public var syncedProgressRatio: Double?
    public var isUnread: Bool

    public init(
        currentPage: Int,
        totalPages: Int,
        chapterProgress: Double = 0,
        isCompleted: Bool = false,
        syncedProgressRatio: Double? = nil,
        isUnread: Bool = false,
    ) {
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.chapterProgress = chapterProgress
        self.isCompleted = isCompleted
        self.syncedProgressRatio = syncedProgressRatio
        self.isUnread = isUnread
    }
}

public struct ReadingProgressUpdate: Equatable, Sendable {
    public var currentPage: Int
    public var totalPages: Int
    public var chapterProgress: Double
    public var maxVisiblePage: Int?
    /// Explicit end-of-book evaluation from the reader (spread last page or text subpage/scroll end).
    public var isAtEnd: Bool?
    public var recordHistory: Bool

    public init(
        currentPage: Int,
        totalPages: Int,
        chapterProgress: Double = 0,
        maxVisiblePage: Int? = nil,
        isAtEnd: Bool? = nil,
        recordHistory: Bool = true,
    ) {
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.chapterProgress = chapterProgress
        self.maxVisiblePage = maxVisiblePage
        self.isAtEnd = isAtEnd
        self.recordHistory = recordHistory
    }
}

public struct JellyfinTickEncodeInput: Equatable, Sendable {
    public var currentPage: Int
    public var totalPages: Int
    public var chapterProgress: Double
    /// Informational: ticks always encode the position. Send `0` instead when *marking* a book completed.
    public var isCompleted: Bool
    public var fileExtension: String
    public var runTimeTicks: Int64?

    public init(
        currentPage: Int,
        totalPages: Int,
        chapterProgress: Double = 0,
        isCompleted: Bool = false,
        fileExtension: String,
        runTimeTicks: Int64? = nil,
    ) {
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.chapterProgress = chapterProgress
        self.isCompleted = isCompleted
        self.fileExtension = fileExtension
        self.runTimeTicks = runTimeTicks
    }
}

/// A remote position stored before the page count was known, to be resolved once the book is opened.
public struct SyncedPositionInput: Equatable, Sendable {
    public var ticks: Int64?
    public var runTimeTicks: Int64?
    public var fallbackRatio: Double?
    public var fileExtension: String
    public var totalPages: Int
    public var isImageBook: Bool

    public init(
        ticks: Int64?,
        runTimeTicks: Int64?,
        fallbackRatio: Double?,
        fileExtension: String,
        totalPages: Int,
        isImageBook: Bool,
    ) {
        self.ticks = ticks
        self.runTimeTicks = runTimeTicks
        self.fallbackRatio = fallbackRatio
        self.fileExtension = fileExtension
        self.totalPages = totalPages
        self.isImageBook = isImageBook
    }
}

/// Pure progress / completion / Jellyfin tick codec.
public enum ReadingProgressMath {
    /// Jellyfin `Book.RunTimeTicks` default (`TimeSpan.TicksPerSecond`).
    public static let epubDefaultRunTimeTicks: Int64 = 10_000_000
    /// Jellyfin `jellyfin-web` comic/PDF ticks per 0-based page index.
    public static let comicPageTickUnit: Int64 = 10_000
    /// Maximum plausible page count when interpreting comic ticks (50,000 pages = 500,000,000 ticks).
    public static let maxPlausibleComicPages: Int = 50_000
    /// Pre-fix Shiori scale (read-only backward-compatibility decode only; NEVER written).
    public static let legacyOversizedTickScale: Int64 = 10_000_000_000
    /// Continuous-scroll text chapter completion threshold.
    public static let webtoonChapterCompletionThreshold: Double = 0.98
    /// Highest ratio an unfinished book can report.
    static let maxIncompleteRatio: Double = 0.9999

    // MARK: Completion & Ratio

    public static func isCompleted(
        resumePage: Int,
        maxVisiblePage: Int? = nil,
        totalPages: Int,
        isTextPage: Bool = false,
        isAtTextChapterEnd: Bool = false,
    ) -> Bool {
        guard totalPages > 0 else { return false }
        let reachedPage = max(resumePage, maxVisiblePage ?? resumePage)
        guard reachedPage >= totalPages - 1 else { return false }
        return isTextPage ? isAtTextChapterEnd : true
    }

    /// `1.0` only for completed books; everything else stays within `0 ... 0.9999`.
    public static func progressRatio(_ snapshot: ReadingProgressSnapshot) -> Double {
        if snapshot.isCompleted {
            return 1.0
        }
        guard snapshot.totalPages > 0 else { return incompleteRatio(snapshot.syncedProgressRatio ?? 0) }
        if snapshot.isUnread {
            return 0.0
        }
        let page = min(max(snapshot.currentPage, 0), snapshot.totalPages - 1)
        let chapter = incompleteRatio(snapshot.chapterProgress)
        return incompleteRatio((Double(page) + chapter) / Double(snapshot.totalPages))
    }

    /// Whole percent for display: `100` only for completed books, `0` only without any progress.
    public static func displayPercent(progress: Double, isCompleted: Bool) -> Int {
        if isCompleted {
            return 100
        }
        guard progress > 0 else { return 0 }
        return Int(min(max((min(progress, 1) * 100).rounded(), 1), 99))
    }

    /// Inverse of `progressRatio`. Ratios within tick rounding error of a page boundary snap to that page.
    public static func position(
        forRatio ratio: Double,
        totalPages: Int,
        scale: Int64 = epubDefaultRunTimeTicks,
        preserveChapterFraction: Bool = true,
    ) -> (currentPage: Int, chapterProgress: Double) {
        guard totalPages > 0, !ratio.isNaN else { return (0, 0) }
        let scaled = min(max(ratio, 0), 1.0) * Double(totalPages)
        let nearest = scaled.rounded()
        let snapEpsilon = min(0.25, max(1e-6, Double(totalPages) / Double(max(scale, 1))))
        if abs(scaled - nearest) <= snapEpsilon {
            return (min(totalPages - 1, max(0, Int(nearest))), 0.0)
        }
        let page = min(totalPages - 1, max(0, Int(floor(scaled))))
        guard preserveChapterFraction else { return (page, 0.0) }
        let fraction = min(max(scaled - Double(page), 0), 1.0)
        return (page, fraction < 1e-6 ? 0.0 : fraction)
    }

    // MARK: Jellyfin Ticks

    /// Ticks for the current position (also for a completed book that is being re-read).
    public static func jellyfinTicks(for input: JellyfinTickEncodeInput) -> Int64 {
        switch JellyfinBookTickFormat.forExtension(input.fileExtension) {
            case .comicPageIndex:
                let lastPage = input.totalPages > 0 ? input.totalPages - 1 : input.currentPage
                return Int64(max(0, min(input.currentPage, lastPage))) * comicPageTickUnit
            case .epubFraction:
                let scale = effectiveRunTimeTicks(input.runTimeTicks)
                let ratio = progressRatio(ReadingProgressSnapshot(
                    currentPage: input.currentPage,
                    totalPages: input.totalPages,
                    chapterProgress: input.chapterProgress,
                ))
                let raw = Int64((ratio * Double(scale)).rounded())
                return min(max(raw, 0), max(0, scale - 1))
        }
    }

    /// Decodes server user data. `PlayedPercentage` is used only when there are no ticks, and only within `0 ... 100`.
    public static func decodeJellyfinProgress(
        userData: JellyfinUserData?,
        fileExtension: String,
        runTimeTicks: Int64?,
        totalPages: Int = 0,
    ) -> JellyfinDecodedProgress {
        guard let userData else { return .none }
        if userData.played == true {
            return .completed
        }
        let ticks = userData.playbackPositionTicks ?? 0
        guard ticks != 0 else { return decodePercentage(userData.playedPercentage) }
        return decodeTicks(ticks, fileExtension: fileExtension, runTimeTicks: runTimeTicks, totalPages: totalPages)
    }

    /// Resolves a stored remote position now that the page count is known (`nil` = nothing usable stored).
    public static func resolvePosition(_ input: SyncedPositionInput) -> (currentPage: Int, chapterProgress: Double)? {
        guard input.totalPages > 0 else { return nil }
        let decoded = decodeTicks(
            input.ticks ?? 0,
            fileExtension: input.fileExtension,
            runTimeTicks: input.runTimeTicks,
            totalPages: input.totalPages,
        )
        let ratio: Double
        switch decoded {
            case let .pageIndex(page):
                return (min(page, input.totalPages - 1), 0.0)
            case let .ratio(value):
                ratio = value
            case .none, .completed:
                guard let fallback = input.fallbackRatio, fallback > 0 else { return nil }
                ratio = fallback
        }
        return position(
            forRatio: ratio,
            totalPages: input.totalPages,
            scale: effectiveRunTimeTicks(input.runTimeTicks),
            preserveChapterFraction: !input.isImageBook,
        )
    }

    // MARK: Decoding Helpers

    private static func effectiveRunTimeTicks(_ runTimeTicks: Int64?) -> Int64 {
        guard let runTimeTicks, runTimeTicks > 0 else { return epubDefaultRunTimeTicks }
        return runTimeTicks
    }

    private static func incompleteRatio(_ value: Double) -> Double {
        value.isNaN ? 0 : min(max(value, 0), maxIncompleteRatio)
    }

    private static func decodePercentage(_ percentage: Double?) -> JellyfinDecodedProgress {
        guard let percentage, percentage.isFinite, percentage > 0, percentage <= 100 else { return .none }
        return .ratio(incompleteRatio(percentage / 100))
    }

    private static func decodeTicks(
        _ ticks: Int64,
        fileExtension: String,
        runTimeTicks: Int64?,
        totalPages: Int,
    ) -> JellyfinDecodedProgress {
        guard ticks > 0 else { return .none }
        switch JellyfinBookTickFormat.forExtension(fileExtension) {
            case .epubFraction:
                return decodeFraction(ticks, nominalScale: effectiveRunTimeTicks(runTimeTicks))
            case .comicPageIndex:
                return decodeComicTicks(ticks, totalPages: totalPages)
        }
    }

    /// Fraction of `nominalScale`, or of the pre-fix Shiori scale when the ticks exceed it.
    private static func decodeFraction(_ ticks: Int64, nominalScale: Int64) -> JellyfinDecodedProgress {
        if ticks <= nominalScale {
            return .ratio(incompleteRatio(Double(ticks) / Double(nominalScale)))
        }
        guard ticks <= legacyOversizedTickScale else { return .none }
        return .ratio(incompleteRatio(Double(ticks) / Double(legacyOversizedTickScale)))
    }

    private static func decodeComicTicks(_ ticks: Int64, totalPages: Int) -> JellyfinDecodedProgress {
        guard ticks <= Int64(maxPlausibleComicPages) * comicPageTickUnit else {
            // Legacy Shiori ratio written to a comic.
            guard ticks <= legacyOversizedTickScale else { return .none }
            return .ratio(incompleteRatio(Double(ticks) / Double(legacyOversizedTickScale)))
        }
        let page = Int((Double(ticks) / Double(comicPageTickUnit)).rounded())
        if totalPages > 0, page >= totalPages {
            // Not a page of this book: another client (or pre-fix Shiori) wrote fraction ticks on a comic.
            return decodeFraction(ticks, nominalScale: epubDefaultRunTimeTicks)
        }
        return page > 0 ? .pageIndex(page) : .none
    }
}
