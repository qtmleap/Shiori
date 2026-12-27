import Foundation

public enum ShelfFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case reading
    case completed
    case favorites
    case downloaded

    public var id: String {
        rawValue
    }

    public var label: String {
        switch self {
            case .all: ShioriL10n.text("すべて")
            case .unread: ShioriL10n.text("未読")
            case .reading: ShioriL10n.text("読書中")
            case .completed: ShioriL10n.text("読了")
            case .favorites: ShioriL10n.text("お気に入り")
            case .downloaded: ShioriL10n.text("DL済")
        }
    }
}

public enum ShelfGrouping: String, CaseIterable, Identifiable, Sendable {
    case series
    case author
    case genre
    case year
    case none

    public var id: String {
        rawValue
    }

    public var label: String {
        switch self {
            case .series: ShioriL10n.text("シリーズ別")
            case .author: ShioriL10n.text("作者別")
            case .genre: ShioriL10n.text("ジャンル別")
            case .year: ShioriL10n.text("発行年別")
            case .none: ShioriL10n.text("まとめなし")
        }
    }

    public var icon: String {
        switch self {
            case .series: "square.stack.3d.up"
            case .author: "person.2"
            case .genre: "tag"
            case .year: "calendar"
            case .none: "rectangle.grid.3x2"
        }
    }
}

public enum ShelfSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recentlyRead
    case titleAscending
    case titleDescending
    case authorAscending
    case yearNewest
    case yearOldest
    case dateAddedNewest

    public var id: String {
        rawValue
    }

    public var label: String {
        switch self {
            case .recentlyRead: ShioriL10n.text("最近読んだ順")
            case .titleAscending: ShioriL10n.text("タイトル (昇順)")
            case .titleDescending: ShioriL10n.text("タイトル (降順)")
            case .authorAscending: ShioriL10n.text("作者順")
            case .yearNewest: ShioriL10n.text("発行年 (新しい順)")
            case .yearOldest: ShioriL10n.text("発行年 (古い順)")
            case .dateAddedNewest: ShioriL10n.text("追加順")
        }
    }
}

extension LibraryStore {
    // MARK: - Shelves

    public func addShelf(name: String, iconName: String = "books.vertical.fill", appearanceOverride: ShelfAppearance? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        catalog.shelves.append(CustomShelf(name: trimmed, iconName: iconName, appearanceOverride: appearanceOverride))
        let shelves = catalog.shelves
        writer?.enqueue { $0.replaceShelves(shelves) }
    }

    public func deleteShelf(id: String) {
        catalog.shelves.removeAll { $0.id == id }
        var changed: [MangaItem] = []
        var impact: CatalogStore.ChangeImpact = .none
        for book in catalog.peekAll() where book.shelfIds.contains(id) {
            if let result = catalog.update(id: book.id, { $0.shelfIds.removeAll { $0 == id } }) {
                impact = max(impact, result.impact)
                changed.append(result.book)
            }
        }
        catalog.publish(impact)
        // Hidden (server-missing) Jellyfin rows must not come back carrying a deleted shelf.
        for (hiddenId, row) in hiddenRemoteBooks where row.shelfIds.contains(id) {
            var stripped = row
            stripped.shelfIds.removeAll { $0 == id }
            hiddenRemoteBooks[hiddenId] = stripped
            changed.append(stripped)
        }
        let shelves = catalog.shelves
        writer?.enqueue { batch in
            batch.replaceShelves(shelves)
            changed.forEach { batch.upsertBook($0) }
        }
    }

    public func toggleBook(_ bookId: String, inShelf shelfId: String) {
        guard let result = catalog.update(id: bookId, { book in
            if book.shelfIds.contains(shelfId) {
                book.shelfIds.removeAll { $0 == shelfId }
            } else {
                book.shelfIds.append(shelfId)
            }
        }) else { return }
        catalog.publish(result.impact)
        writer?.upsertBook(result.book)
    }

    // MARK: - Filtering / Grouping (regex-free; uses pre-computed `BookDerived`)

    // swiftlint:disable:next cyclomatic_complexity
    public func filteredBooks(
        shelfId: String?,
        filter: ShelfFilter,
        searchText: String,
        sortOrder: ShelfSortOrder,
    ) -> [MangaItem] {
        var result = catalog.books

        if let shelfId {
            result = result.filter { $0.shelfIds.contains(shelfId) }
        }

        switch filter {
            case .all: break
            case .unread: result = result.filter(\.isUnread)
            case .reading: result = result.filter(\.isReading)
            case .completed: result = result.filter(\.isCompleted)
            case .favorites: result = result.filter(\.isFavorite)
            case .downloaded: result = result.filter { downloadManager.hasLocalFile($0) }
        }

        let derived = catalog.derivedById
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            result = result.filter { book in
                (derived[book.id] ?? BookDerived(book: book)).searchText.contains(query)
            }
        }

        switch sortOrder {
            case .recentlyRead:
                result.sort { ($0.lastReadDate ?? $0.dateAdded) > ($1.lastReadDate ?? $1.dateAdded) }
            case .titleAscending:
                result = CatalogComputation.sortedByTitle(result, derived: derived, ascending: true)
            case .titleDescending:
                result = CatalogComputation.sortedByTitle(result, derived: derived, ascending: false)
            case .dateAddedNewest:
                result.sort { $0.dateAdded > $1.dateAdded }
            case .authorAscending:
                result = CatalogComputation.sortedByAuthor(result, derived: derived)
            case .yearNewest:
                result.sort { ($0.publicationYear ?? 0) > ($1.publicationYear ?? 0) }
            case .yearOldest:
                result.sort { ($0.publicationYear ?? 9999) < ($1.publicationYear ?? 9999) }
        }
        return result
    }

    /// Derived-key map for arbitrary items: catalog entries are reused only when their catalog fields match.
    private func derivedMap(for items: [MangaItem]) -> [String: BookDerived] {
        var map: [String: BookDerived] = [:]
        map.reserveCapacity(items.count)
        for item in items {
            map[item.id] = catalog.derived(for: item)
        }
        return map
    }

    /// Groups books by Series, Author, Genre, or Publication Year for Apple Books-style categorized shelves.
    /// Series are ordered as in `groupIntoSeries(_:sortOrder:)`; the other groupings have their own fixed order.
    public func groupBooks(
        _ items: [MangaItem],
        by grouping: ShelfGrouping,
        sortOrder: ShelfSortOrder? = nil,
    ) -> [MangaSeriesGroup] {
        let derived = derivedMap(for: items)
        switch grouping {
            case .series:
                return CatalogComputation.seriesGroups(from: items, derived: derived, sortOrder: sortOrder)
            case .author:
                return CatalogComputation.authorGroups(from: items, derived: derived, unknownAuthor: ShioriL10n.text("作者不明"))
            case .genre:
                return CatalogComputation.genreGroups(from: items, derived: derived, otherGenre: ShioriL10n.text("その他"))
            case .year:
                return CatalogComputation.yearGroups(
                    from: items,
                    derived: derived,
                    unknownYear: ShioriL10n.text("発行年不明"),
                    yearLabel: { ShioriL10n.text("\($0)年") },
                )
            case .none:
                return items.map { MangaSeriesGroup(
                    id: $0.id,
                    name: derived[$0.id]?.displayTitle ?? $0.displayTitle,
                    books: [$0],
                ) }
        }
    }

    /// Stacks `items` by series, keeping their order (sort them first, e.g. with `filteredBooks`).
    /// - Parameter sortOrder: The order `items` were sorted by. Pass it for shelves: a flat `.recentlyRead` list does not
    ///   say which *series* was read last, so those stacks are ranked by series activity like the default shelf.
    public func groupIntoSeries(_ items: [MangaItem], sortOrder: ShelfSortOrder? = nil) -> [MangaSeriesGroup] {
        CatalogComputation.seriesGroups(from: items, derived: derivedMap(for: items), sortOrder: sortOrder)
    }
}
