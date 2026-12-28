import Foundation

// MARK: - Genre / Year Grouping & Sorting

extension CatalogComputation {
    public static func genreGroups(from items: [MangaItem], derived: [String: BookDerived],
                                   otherGenre: String) -> [MangaSeriesGroup]
    {
        var bucket: [String: [MangaItem]] = [:]
        for book in items {
            let keys: [String] = if !book.genres.isEmpty {
                book.genres
            } else if !book.tags.isEmpty {
                book.tags
            } else if let imprint = Self.derived(book, derived).imprint {
                [imprint]
            } else {
                [otherGenre]
            }
            for key in keys {
                bucket[key, default: []].append(book)
            }
        }
        return bucket.map { name, books in
            MangaSeriesGroup(id: "genre-\(name)", name: name, books: sortedByTitle(books, derived: derived))
        }.sorted { lhs, rhs in
            if lhs.name == otherGenre {
                return false
            }
            if rhs.name == otherGenre {
                return true
            }
            return lhs.books.count > rhs.books.count
        }
    }

    public static func yearGroups(
        from items: [MangaItem],
        derived: [String: BookDerived],
        unknownYear: String,
        yearLabel: (Int) -> String,
    ) -> [MangaSeriesGroup] {
        var bucket: [String: [MangaItem]] = [:]
        for book in items {
            let key = book.publicationYear.map(yearLabel) ?? unknownYear
            bucket[key, default: []].append(book)
        }
        return bucket.map { name, books in
            MangaSeriesGroup(id: "year-\(name)", name: name, books: sortedByTitle(books, derived: derived))
        }.sorted { lhs, rhs in
            if lhs.name == unknownYear {
                return false
            }
            if rhs.name == unknownYear {
                return true
            }
            return lhs.name > rhs.name
        }
    }

    /// Decorate-sort-undecorate by pre-computed `BookDerived.titleSortKey` (no regex in the comparator).
    public static func sortedByTitle(_ books: [MangaItem], derived: [String: BookDerived],
                                     ascending: Bool = true) -> [MangaItem]
    {
        let decorated = books.map { ($0, Self.derived($0, derived).titleSortKey) }
        let wanted: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        return decorated.sorted { $0.1.localizedStandardCompare($1.1) == wanted }.map(\.0)
    }

    /// Books without a valid author come last, whatever script the other names use.
    public static func sortedByAuthor(_ books: [MangaItem], derived: [String: BookDerived]) -> [MangaItem] {
        let decorated = books.map { ($0, Self.derived($0, derived).displayAuthor) }
        return decorated.sorted { lhs, rhs in
            guard let left = lhs.1 else { return false }
            guard let right = rhs.1 else { return true }
            return left.localizedStandardCompare(right) == .orderedAscending
        }.map(\.0)
    }
}
