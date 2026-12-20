import Foundation

/// Pre-computed, regex-free derived keys for a single `MangaItem`.
///
/// Every value here depends only on *catalog* fields (title / seriesName / author / tags / genres),
/// never on reading state, so it is computed exactly once per catalog change (at import / sync / launch,
/// off the main thread) and reused by sorting, filtering, grouping, search and recommendations.
/// This removes all `NSRegularExpression` work from SwiftUI `body` evaluation and from O(N log N) sort comparators.
public struct BookDerived: Hashable, Sendable {
    /// `MangaItem.displayTitle` (publisher / ASIN / bonus suffixes stripped).
    public let displayTitle: String
    /// `MangaItem.displaySeriesName` (series grouping key & label).
    public let seriesName: String
    /// `MangaItem.normalizedAuthors` (split, cleaned, de-duplicated author names).
    public let authors: [String]
    /// `MangaItem.authorGroupingKey(for:)` for each entry of `authors` (same order).
    public let authorKeys: [String]
    /// Comma-joined `authors`, or `nil` when no valid author exists (`MangaItem.displayAuthor`).
    public let displayAuthor: String?
    /// `MangaItem.inferredImprint`.
    public let imprint: String?
    /// Lower-cased `imprint` used by recommendations.
    public let imprintKey: String?
    /// Lower-cased genres used by recommendations.
    public let genreKeys: [String]
    /// Sort key for title ordering (compare with `localizedStandardCompare`).
    public let titleSortKey: String
    /// Sort key for author ordering (`displayAuthor ?? "ん"`, so unknown authors sort last).
    public let authorSortKey: String
    /// Lower-cased haystack (title / raw author / raw series / tags) for case-insensitive search.
    public let searchText: String

    public init(book: MangaItem) {
        let title = MangaItem.stripPublisherSuffixes(from: book.title)
        let series: String = if let raw = book.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            MangaItem.inferSeriesName(from: raw)
        } else {
            MangaItem.inferSeriesName(from: book.title)
        }
        let authors = MangaItem.parseAuthors(from: book.author, bookTitle: book.title)
        let displayAuthor = authors.isEmpty ? nil : authors.joined(separator: ", ")
        let imprint = book.inferredImprint

        displayTitle = title
        seriesName = series
        self.authors = authors
        authorKeys = authors.map(MangaItem.authorGroupingKey(for:))
        self.displayAuthor = displayAuthor
        self.imprint = imprint
        imprintKey = imprint?.lowercased()
        genreKeys = book.genres.map { $0.lowercased() }
        titleSortKey = title
        authorSortKey = displayAuthor ?? "ん"

        var haystack = book.title.lowercased()
        if let author = book.author { haystack += "\u{1F}" + author.lowercased() }
        if let rawSeries = book.seriesName { haystack += "\u{1F}" + rawSeries.lowercased() }
        for tag in book.tags { haystack += "\u{1F}" + tag.lowercased() }
        searchText = haystack
    }

    public var primaryAuthorKey: String? { authorKeys.first }
}

extension MangaItem {
    /// `true` when every field that influences grouping, sorting, search, display metadata or
    /// `BookDerived` is identical. Reading-state fields (`currentPage`, `totalPages`, `lastReadDate`,
    /// `isCompleted`, `isFavorite`, per-book reader options), shelf membership and local-file fields are ignored.
    public func hasSameCatalogFields(as other: MangaItem) -> Bool {
        id == other.id &&
            title == other.title &&
            seriesName == other.seriesName &&
            volumeNumber == other.volumeNumber &&
            author == other.author &&
            overview == other.overview &&
            source == other.source &&
            jellyfinItemId == other.jellyfinItemId &&
            jellyfinParentId == other.jellyfinParentId &&
            primaryImageTag == other.primaryImageTag &&
            serverURL == other.serverURL &&
            fileExtension == other.fileExtension &&
            dateAdded == other.dateAdded &&
            tags == other.tags &&
            genres == other.genres &&
            publicationYear == other.publicationYear
    }

    /// `true` when the change flips a status that affects filters / recommendations
    /// (unread ⇄ reading, completed, favorite).
    public func hasSameReadingStatus(as other: MangaItem) -> Bool {
        isUnread == other.isUnread &&
            isCompleted == other.isCompleted &&
            isFavorite == other.isFavorite
    }
}
