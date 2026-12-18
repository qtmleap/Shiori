import Foundation

/// Immutable result of one background catalog derivation pass (stale-while-revalidate payload).
///
/// `MangaSeriesGroup.books` inside this snapshot are value copies taken at computation time:
/// catalog metadata is accurate but reading state (`currentPage`, `lastReadDate`, …) may be stale.
/// Always resolve the live item via `LibraryStore.book(id:)` / `CatalogStore.book(id:)` (or read
/// `ReadingStateStore.state(for:)`) before showing progress or opening the reader.
public struct CatalogDerivedSnapshot: Sendable {
    /// `CatalogStore.catalogGeneration` this snapshot was computed from.
    public var generation: Int
    public var allSeriesGroups: [MangaSeriesGroup]
    public var allAuthorGroups: [MangaSeriesGroup]
    public var discoverAuthorGroups: [MangaSeriesGroup]
    public var discoverTitleGroups: [MangaSeriesGroup]
    /// Top `CatalogComputation.prewarmLimit` recently-added series (`recentlyAddedSeries(limit:)` slices this).
    public var recentlyAdded: [MangaSeriesGroup]
    /// Top `CatalogComputation.prewarmLimit` recommended series (`recommendedSeries(limit:)` slices this).
    public var recommended: [MangaSeriesGroup]
    /// Series display name → book IDs (volume order).
    public var seriesIndex: [String: [String]]
    /// Normalized author key (`MangaItem.authorGroupingKey`) → book IDs (title order).
    /// Books without a valid author are stored under `CatalogComputation.unknownAuthorIndexKey`.
    public var authorIndex: [String: [String]]

    public static let empty = CatalogDerivedSnapshot(
        generation: -1,
        allSeriesGroups: [],
        allAuthorGroups: [],
        discoverAuthorGroups: [],
        discoverTitleGroups: [],
        recentlyAdded: [],
        recommended: [],
        seriesIndex: [:],
        authorIndex: [:]
    )
}

/// Pure, thread-safe catalog derivation helpers. Every function is `nonisolated` / `Sendable`-only so it can run
/// on a detached background task. No function here evaluates a regular expression for books whose
/// `BookDerived` is supplied (all sort comparators use decorate-sort-undecorate on pre-computed keys).
public enum CatalogComputation {
    /// Number of Recommended / Recently Added series pre-computed per pass; smaller limits are O(1) prefixes.
    public static let prewarmLimit = 60
    /// `authorIndex` key for books without a valid author.
    public static let unknownAuthorIndexKey = "\u{0}unknown"

    // MARK: Derived Map

    public static func derivedMap(for books: [MangaItem], reusing existing: [String: BookDerived] = [:]) -> [String: BookDerived] {
        var map: [String: BookDerived] = [:]
        map.reserveCapacity(books.count)
        for book in books {
            map[book.id] = existing[book.id] ?? BookDerived(book: book)
        }
        return map
    }

    @inline(__always)
    static func derived(_ book: MangaItem, _ map: [String: BookDerived]) -> BookDerived {
        map[book.id] ?? BookDerived(book: book)
    }

    // MARK: Full Snapshot

    public static func buildSnapshot(
        books: [MangaItem],
        derived: [String: BookDerived],
        unknownAuthor: String,
        generation: Int,
        now: Date = Date()
    ) -> CatalogDerivedSnapshot {
        let series = seriesGroups(from: books, derived: derived)
        let authors = authorGroups(from: books, derived: derived, unknownAuthor: unknownAuthor)
        let discoverAuthors = authors.filter { $0.name != unknownAuthor }
        let discoverTitles = sortedByName(series)
        let recent = recentlyAdded(from: series, limit: prewarmLimit)
        let recommended = recommended(from: books, allGroups: series, derived: derived, limit: prewarmLimit, now: now)

        var seriesIndex: [String: [String]] = [:]
        seriesIndex.reserveCapacity(series.count)
        for group in series {
            seriesIndex[group.name] = group.books.map(\.id)
        }
        var authorIndex: [String: [String]] = [:]
        authorIndex.reserveCapacity(authors.count)
        for group in authors {
            let key = group.name == unknownAuthor ? unknownAuthorIndexKey : String(group.id.dropFirst("author-".count))
            authorIndex[key] = group.books.map(\.id)
        }

        return CatalogDerivedSnapshot(
            generation: generation,
            allSeriesGroups: series,
            allAuthorGroups: authors,
            discoverAuthorGroups: discoverAuthors,
            discoverTitleGroups: discoverTitles,
            recentlyAdded: recent,
            recommended: recommended,
            seriesIndex: seriesIndex,
            authorIndex: authorIndex
        )
    }

    // MARK: Series

    public static func seriesGroups(from items: [MangaItem], derived: [String: BookDerived]) -> [MangaSeriesGroup] {
        var buckets: [String: [MangaItem]] = [:]
        for book in items {
            buckets[Self.derived(book, derived).seriesName, default: []].append(book)
        }
        // Decorate: pre-compute each group's activity date once instead of inside the comparator.
        var decorated: [(group: MangaSeriesGroup, activity: Date)] = []
        decorated.reserveCapacity(buckets.count)
        for (name, books) in buckets {
            let sortedBooks = books.sorted { lhs, rhs in
                if let lv = lhs.volumeNumber, let rv = rhs.volumeNumber, lv != rv {
                    return lv < rv
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            var activity = Date.distantPast
            var newestAdded = Date.distantPast
            var hasRead = false
            for book in sortedBooks {
                if let read = book.lastReadDate {
                    hasRead = true
                    if read > activity { activity = read }
                }
                if book.dateAdded > newestAdded { newestAdded = book.dateAdded }
            }
            decorated.append((MangaSeriesGroup(id: name, name: name, books: sortedBooks), hasRead ? activity : newestAdded))
        }
        decorated.sort { lhs, rhs in
            if lhs.activity != rhs.activity { return lhs.activity > rhs.activity }
            return lhs.group.name.localizedStandardCompare(rhs.group.name) == .orderedAscending
        }
        return decorated.map(\.group)
    }

    public static func sortedByName(_ groups: [MangaSeriesGroup]) -> [MangaSeriesGroup] {
        groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Authors

    public static func authorGroups(from items: [MangaItem], derived: [String: BookDerived], unknownAuthor: String) -> [MangaSeriesGroup] {
        var bucket: [String: [MangaItem]] = [:]
        var spellingCounts: [String: [String: Int]] = [:]

        for book in items {
            let d = Self.derived(book, derived)
            if d.authors.isEmpty {
                bucket[unknownAuthor, default: []].append(book)
            } else {
                for (author, key) in zip(d.authors, d.authorKeys) {
                    bucket[key, default: []].append(book)
                    spellingCounts[key, default: [:]][author, default: 0] += 1
                }
            }
        }

        var groups: [MangaSeriesGroup] = []
        groups.reserveCapacity(bucket.count)
        for (key, books) in bucket {
            let displayName: String
            if key == unknownAuthor {
                displayName = unknownAuthor
            } else {
                displayName = spellingCounts[key]?.max { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value < rhs.value }
                    return lhs.key.count < rhs.key.count
                }?.key ?? key
            }
            groups.append(MangaSeriesGroup(id: "author-\(key)", name: displayName, books: sortedByTitle(books, derived: derived)))
        }
        return groups.sorted { lhs, rhs in
            if lhs.name == unknownAuthor { return false }
            if rhs.name == unknownAuthor { return true }
            if lhs.books.count != rhs.books.count {
                return lhs.books.count > rhs.books.count
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: Genre / Year

    public static func genreGroups(from items: [MangaItem], derived: [String: BookDerived], otherGenre: String) -> [MangaSeriesGroup] {
        var bucket: [String: [MangaItem]] = [:]
        for book in items {
            let keys: [String]
            if !book.genres.isEmpty {
                keys = book.genres
            } else if !book.tags.isEmpty {
                keys = book.tags
            } else if let imprint = Self.derived(book, derived).imprint {
                keys = [imprint]
            } else {
                keys = [otherGenre]
            }
            for key in keys {
                bucket[key, default: []].append(book)
            }
        }
        return bucket.map { name, books in
            MangaSeriesGroup(id: "genre-\(name)", name: name, books: sortedByTitle(books, derived: derived))
        }.sorted { lhs, rhs in
            if lhs.name == otherGenre { return false }
            if rhs.name == otherGenre { return true }
            return lhs.books.count > rhs.books.count
        }
    }

    public static func yearGroups(from items: [MangaItem], derived: [String: BookDerived], unknownYear: String, yearLabel: (Int) -> String) -> [MangaSeriesGroup] {
        var bucket: [String: [MangaItem]] = [:]
        for book in items {
            let key = book.publicationYear.map(yearLabel) ?? unknownYear
            bucket[key, default: []].append(book)
        }
        return bucket.map { name, books in
            MangaSeriesGroup(id: "year-\(name)", name: name, books: sortedByTitle(books, derived: derived))
        }.sorted { lhs, rhs in
            if lhs.name == unknownYear { return false }
            if rhs.name == unknownYear { return true }
            return lhs.name > rhs.name
        }
    }

    /// Decorate-sort-undecorate by pre-computed `BookDerived.titleSortKey` (no regex in the comparator).
    public static func sortedByTitle(_ books: [MangaItem], derived: [String: BookDerived], ascending: Bool = true) -> [MangaItem] {
        let decorated = books.map { ($0, Self.derived($0, derived).titleSortKey) }
        let wanted: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
        return decorated.sorted { $0.1.localizedStandardCompare($1.1) == wanted }.map(\.0)
    }

    public static func sortedByAuthor(_ books: [MangaItem], derived: [String: BookDerived]) -> [MangaItem] {
        let decorated = books.map { ($0, Self.derived($0, derived).authorSortKey) }
        return decorated.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
    }

    // MARK: Recently Added

    public static func recentlyAdded(from series: [MangaSeriesGroup], limit: Int) -> [MangaSeriesGroup] {
        let decorated = series.map { group -> (MangaSeriesGroup, Date) in
            (group, group.books.lazy.map(\.dateAdded).max() ?? .distantPast)
        }
        return decorated
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.name.localizedStandardCompare(rhs.0.name) == .orderedAscending
            }
            .prefix(limit)
            .map(\.0)
    }

    // MARK: Recommended

    public static func recommended(
        from books: [MangaItem],
        allGroups: [MangaSeriesGroup],
        derived: [String: BookDerived],
        limit: Int,
        now: Date = Date()
    ) -> [MangaSeriesGroup] {
        guard !allGroups.isEmpty, limit > 0 else { return [] }

        var likedAuthors = Set<String>()
        var likedGenres = Set<String>()
        var likedImprints = Set<String>()
        for book in books where book.isFavorite || book.lastReadDate != nil || book.isCompleted {
            let d = Self.derived(book, derived)
            likedAuthors.formUnion(d.authorKeys)
            likedGenres.formUnion(d.genreKeys)
            if let imprint = d.imprintKey { likedImprints.insert(imprint) }
        }

        let unreadGroups = allGroups.filter { group in group.books.allSatisfy(\.isUnread) }
        let candidates = unreadGroups.isEmpty ? allGroups : unreadGroups
        let daySeed = UInt64(Calendar.current.ordinality(of: .day, in: .era, for: now) ?? 1)

        struct Ranked {
            let group: MangaSeriesGroup
            let score: Int
            let hash: UInt64
            let primaryAuthor: String?
            let primaryImprint: String?
            let primaryGenre: String?
        }

        // Decorate: every per-group key is computed exactly once.
        var ranked: [Ranked] = []
        ranked.reserveCapacity(candidates.count)
        for group in candidates {
            var groupAuthors = Set<String>()
            var groupGenres = Set<String>()
            var groupImprints = Set<String>()
            for book in group.books {
                let d = Self.derived(book, derived)
                groupAuthors.formUnion(d.authorKeys)
                groupGenres.formUnion(d.genreKeys)
                if let imprint = d.imprintKey { groupImprints.insert(imprint) }
            }
            var score = 0
            if !groupAuthors.isDisjoint(with: likedAuthors) { score += 50 }
            if !groupGenres.isDisjoint(with: likedGenres) { score += 25 }
            if !groupImprints.isDisjoint(with: likedImprints) { score += 15 }
            if group.books.count >= 2 { score += 10 }
            if group.representativeBook?.primaryImageTag != nil { score += 5 }

            var h: UInt64 = 14695981039346656037 ^ daySeed
            for byte in group.id.utf8 {
                h ^= UInt64(byte)
                h = h &* 1099511628211
            }
            let rep = group.representativeBook.map { Self.derived($0, derived) }
            ranked.append(Ranked(
                group: group,
                score: score,
                hash: h,
                primaryAuthor: rep?.primaryAuthorKey,
                primaryImprint: rep?.imprintKey,
                primaryGenre: rep?.genreKeys.first
            ))
        }
        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.hash < rhs.hash
        }

        // Diversity cap: at most 2 per primary author / imprint / genre.
        var pool: [Ranked] = []
        pool.reserveCapacity(limit)
        var authorCounts: [String: Int] = [:]
        var imprintCounts: [String: Int] = [:]
        var genreCounts: [String: Int] = [:]
        for entry in ranked {
            if pool.count >= limit { break }
            if let key = entry.primaryAuthor, authorCounts[key, default: 0] >= 2 { continue }
            if let key = entry.primaryImprint, imprintCounts[key, default: 0] >= 2 { continue }
            if let key = entry.primaryGenre, genreCounts[key, default: 0] >= 2 { continue }
            pool.append(entry)
            if let key = entry.primaryAuthor { authorCounts[key, default: 0] += 1 }
            if let key = entry.primaryImprint { imprintCounts[key, default: 0] += 1 }
            if let key = entry.primaryGenre { genreCounts[key, default: 0] += 1 }
        }

        // Interleave so neighbours never share imprint/author when avoidable (pool ≤ limit, keys pre-computed).
        var selected: [MangaSeriesGroup] = []
        selected.reserveCapacity(pool.count)
        var remaining = pool
        var lastAuthor: String?
        var lastImprint: String?
        while !remaining.isEmpty {
            let nextIdx = remaining.firstIndex { entry in
                let sameImprint = lastImprint != nil && entry.primaryImprint == lastImprint
                let sameAuthor = lastAuthor != nil && entry.primaryAuthor == lastAuthor
                return !sameImprint && !sameAuthor
            } ?? remaining.startIndex
            let picked = remaining.remove(at: nextIdx)
            selected.append(picked.group)
            lastAuthor = picked.primaryAuthor
            lastImprint = picked.primaryImprint
        }
        return selected
    }

    // MARK: Random

    /// Deterministic SplitMix64 Fisher–Yates shuffle prefix.
    public static func randomSeries(from allGroups: [MangaSeriesGroup], seed: UInt64, limit: Int) -> [MangaSeriesGroup] {
        var groups = allGroups
        guard groups.count > 1 else { return groups }
        var state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        func nextRandom() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        for i in stride(from: groups.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            if i != j {
                groups.swapAt(i, j)
            }
        }
        return Array(groups.prefix(limit))
    }
}
