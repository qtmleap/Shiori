import ShioriCore
import SwiftUI

/// One categorized (author / genre / year) swipe shelf, with the author's series stacks pre-grouped.
struct CategorizedShelf: Identifiable {
    let group: MangaSeriesGroup
    let seriesPreview: [MangaSeriesGroup]?

    var id: String {
        group.id
    }
}

/// A shelf row with a stable identity (the first element's ID), so rows are not rebuilt on every change.
struct ShelfRow<Item: Identifiable>: Identifiable where Item.ID == String {
    let id: String
    let items: [Item]
}

/// Memoizes the bookshelf's filter → sort → grouping → row chunking pipeline.
///
/// A plain (non-observable) reference held in `@State` and resolved synchronously from `body`: when the key is
/// unchanged every accessor is O(1), so re-evaluations triggered by unrelated state (search bar reveal, sheets,
/// continue-reading reorders) never re-sort or re-group the library.
@MainActor
final class BookshelfQueryCache {
    struct Key: Hashable {
        var catalogRevision: Int
        var snapshotGeneration: Int
        var localFilesRevision: Int
        var shelfId: String?
        var filter: ShelfFilter
        var searchText: String
        var sortOrder: ShelfSortOrder
        var grouping: ShelfGrouping
        var stackSeries: Bool
    }

    private var key: Key?
    /// Readable so hosted tests can tell what the view has really computed, without triggering a computation.
    private(set) var cachedBooks: [MangaItem]?
    private var cachedSeriesGroups: [MangaSeriesGroup]?
    private var cachedCategorized: [CategorizedShelf]?
    private var cachedSeriesRows: (columns: Int, rows: [ShelfRow<MangaSeriesGroup>])?
    private var cachedBookRows: (columns: Int, rows: [ShelfRow<MangaItem>])?

    /// Invalidates every memoized result when `key` differs from the last one.
    func prepare(_ newKey: Key) {
        guard newKey != key else { return }
        key = newKey
        cachedBooks = nil
        cachedSeriesGroups = nil
        cachedCategorized = nil
        cachedSeriesRows = nil
        cachedBookRows = nil
    }

    func books(_ compute: () -> [MangaItem]) -> [MangaItem] {
        if let cachedBooks {
            return cachedBooks
        }
        let result = compute()
        cachedBooks = result
        return result
    }

    func seriesGroups(_ compute: () -> [MangaSeriesGroup]) -> [MangaSeriesGroup] {
        if let cachedSeriesGroups {
            return cachedSeriesGroups
        }
        let result = compute()
        cachedSeriesGroups = result
        return result
    }

    func categorized(_ compute: () -> [CategorizedShelf]) -> [CategorizedShelf] {
        if let cachedCategorized {
            return cachedCategorized
        }
        let result = compute()
        cachedCategorized = result
        return result
    }

    func seriesRows(columns: Int, _ groups: () -> [MangaSeriesGroup]) -> [ShelfRow<MangaSeriesGroup>] {
        if let cachedSeriesRows, cachedSeriesRows.columns == columns {
            return cachedSeriesRows.rows
        }
        let rows = Self.rows(from: groups(), columns: columns)
        cachedSeriesRows = (columns, rows)
        return rows
    }

    func bookRows(columns: Int, _ books: () -> [MangaItem]) -> [ShelfRow<MangaItem>] {
        if let cachedBookRows, cachedBookRows.columns == columns {
            return cachedBookRows.rows
        }
        let rows = Self.rows(from: books(), columns: columns)
        cachedBookRows = (columns, rows)
        return rows
    }

    private static func rows<Item: Identifiable>(from items: [Item], columns: Int) -> [ShelfRow<Item>] where Item.ID == String {
        items.chunked(into: columns).compactMap { chunk in
            guard let first = chunk.first else { return nil }
            return ShelfRow(id: "row-\(first.id)", items: chunk)
        }
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0 ..< Swift.min($0 + size, count)])
        }
    }
}
