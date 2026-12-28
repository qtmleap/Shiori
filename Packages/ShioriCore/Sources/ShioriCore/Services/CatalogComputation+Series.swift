import Foundation

extension CatalogComputation {
    // MARK: Series

    /// Stacks books by series. The stacks follow the order of `items` (each one sits where its first book was), so the
    /// caller's sort order carries over; volumes inside a stack are always in reading order.
    public static func seriesGroups(from items: [MangaItem], derived: [String: BookDerived]) -> [MangaSeriesGroup] {
        var names: [String] = []
        var buckets: [String: [MangaItem]] = [:]
        for book in items {
            let name = Self.derived(book, derived).seriesName
            if buckets[name] == nil {
                names.append(name)
            }
            buckets[name, default: []].append(book)
        }
        return names.map { name in
            MangaSeriesGroup(id: name, name: name, books: (buckets[name] ?? []).sorted(by: isInVolumeOrder))
        }
    }

    /// Stacks books by series for a shelf sorted by `sortOrder`. `.recentlyRead` ranks whole series by activity, exactly
    /// like the default shelf snapshot; every other order keeps the order of `items`.
    static func seriesGroups(
        from items: [MangaItem],
        derived: [String: BookDerived],
        sortOrder: ShelfSortOrder?,
    ) -> [MangaSeriesGroup] {
        let groups = seriesGroups(from: items, derived: derived)
        return sortOrder == .recentlyRead ? sortedByActivity(groups) : groups
    }

    /// Strict weak ordering: numbered volumes by number, then unnumbered ones; ties by title, then ID.
    private static func isInVolumeOrder(_ lhs: MangaItem, _ rhs: MangaItem) -> Bool {
        switch (lhs.volumeNumber, rhs.volumeNumber) {
            case let (left?, right?) where left != right: return left < right
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
        }
        let titles = lhs.title.localizedStandardCompare(rhs.title)
        return titles == .orderedSame ? lhs.id < rhs.id : titles == .orderedAscending
    }

    /// Default shelf / `.recentlyRead` order: most recent activity first (last read, or date added while nothing has been read).
    static func sortedByActivity(_ groups: [MangaSeriesGroup]) -> [MangaSeriesGroup] {
        // Decorate: compute each group's activity date once instead of inside the comparator.
        groups.map { ($0, $0.latestActivityDate) }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 {
                    return lhs.1 > rhs.1
                }
                return lhs.0.name.localizedStandardCompare(rhs.0.name) == .orderedAscending
            }
            .map(\.0)
    }

    public static func sortedByName(_ groups: [MangaSeriesGroup]) -> [MangaSeriesGroup] {
        groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
