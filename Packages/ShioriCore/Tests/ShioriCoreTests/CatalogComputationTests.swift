@testable import ShioriCore
import XCTest

/// Series grouping: volume order inside a stack and the order of the stacks.
@MainActor
final class CatalogSeriesGroupingTests: XCTestCase {
    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    private func permutations<T>(_ items: [T]) -> [[T]] {
        guard items.count > 1 else { return [items] }
        return items.indices.flatMap { index -> [[T]] in
            var rest = items
            let head = rest.remove(at: index)
            return permutations(rest).map { [head] + $0 }
        }
    }

    private func groupedIds(_ books: [MangaItem]) -> [[String]] {
        CatalogComputation.seriesGroups(from: books, derived: CatalogComputation.derivedMap(for: books)).map(\.bookIds)
    }

    private func makeStore(_ books: [MangaItem]) -> LibraryStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
        )
        store.books = books
        return store
    }

    /// Titles contradict the volume numbers, so mixing "by number" with "by title" would form a cycle
    /// (v1 < v2 by number, v2 < extra < v1 by title).
    func testVolumeOrderIsIdenticalForEveryInputPermutation() {
        let books = [
            MangaItem(id: "v1", title: "C", seriesName: "Saga", volumeNumber: 1),
            MangaItem(id: "v2", title: "A", seriesName: "Saga", volumeNumber: 2),
            MangaItem(id: "extra", title: "B", seriesName: "Saga"),
        ]
        let orders = permutations(books)
        XCTAssertEqual(orders.count, 6)
        XCTAssertEqual(Set(orders.map(groupedIds)), [[["v1", "v2", "extra"]]])
    }

    func testVolumeTiesFallBackToTitleThenId() {
        let books = [
            MangaItem(id: "n2", title: "Same", seriesName: "Saga", volumeNumber: 1),
            MangaItem(id: "n1", title: "Same", seriesName: "Saga", volumeNumber: 1),
            MangaItem(id: "n0", title: "Zed", seriesName: "Saga", volumeNumber: 1),
            MangaItem(id: "u2", title: "Guide", seriesName: "Saga"),
            MangaItem(id: "u1", title: "Guide", seriesName: "Saga"),
        ]
        XCTAssertEqual(Set(permutations(books).map(groupedIds)), [[["n1", "n2", "n0", "u1", "u2"]]])
    }

    /// The same path the bookshelf uses: sort the books, then stack them.
    func testStackedSeriesKeepTheSelectedSortOrder() {
        let store = makeStore([
            MangaItem(id: "b1", title: "Beta 1", volumeNumber: 1, author: "Carol", lastReadDate: date(900),
                      dateAdded: date(10), publicationYear: 2019),
            MangaItem(id: "g1", title: "Gamma 1", volumeNumber: 1, author: "Alice", lastReadDate: date(500),
                      dateAdded: date(30), publicationYear: 2023),
            MangaItem(id: "a2", title: "Alpha 2", volumeNumber: 2, author: "Bob", lastReadDate: date(100),
                      dateAdded: date(20), publicationYear: 2021),
            MangaItem(id: "a1", title: "Alpha 1", volumeNumber: 1, author: "Bob", lastReadDate: date(50),
                      dateAdded: date(15), publicationYear: 2020),
        ])
        let expected: [ShelfSortOrder: [String]] = [
            .recentlyRead: ["Beta", "Gamma", "Alpha"],
            .titleAscending: ["Alpha", "Beta", "Gamma"],
            .titleDescending: ["Gamma", "Beta", "Alpha"],
            .authorAscending: ["Gamma", "Alpha", "Beta"],
            .yearNewest: ["Gamma", "Alpha", "Beta"],
            .yearOldest: ["Beta", "Alpha", "Gamma"],
            .dateAddedNewest: ["Gamma", "Alpha", "Beta"],
        ]
        for order in ShelfSortOrder.allCases {
            let sorted = store.filteredBooks(shelfId: nil, filter: .all, searchText: "", sortOrder: order)
            for groups in [
                store.groupIntoSeries(sorted, sortOrder: order),
                store.groupBooks(sorted, by: .series, sortOrder: order),
            ] {
                XCTAssertEqual(groups.map(\.name), expected[order], "\(order)")
                // Volumes inside a stack always read 1, 2, … whatever the shelf order is.
                XCTAssertEqual(groups.first { $0.name == "Alpha" }?.bookIds, ["a1", "a2"], "\(order)")
            }
        }
    }

    /// "Saga" was read long ago but has a brand-new unread volume; "Tale" was read since. The new volume must not lift
    /// "Saga" over "Tale", whether the shelf shows the snapshot or a searched / filtered result.
    func testRecentlyReadRanksSeriesAlikeWithAndWithoutSearch() {
        let books = [
            MangaItem(id: "s1", title: "Saga 1", volumeNumber: 1, isFavorite: true, lastReadDate: date(100),
                      dateAdded: date(10), tags: ["hit"], publicationYear: 2020),
            MangaItem(id: "s2", title: "Saga 2", volumeNumber: 2, isFavorite: true, dateAdded: date(1000),
                      tags: ["hit"], publicationYear: 2024),
            MangaItem(id: "t1", title: "Tale 1", volumeNumber: 1, isFavorite: true, lastReadDate: date(500),
                      dateAdded: date(5), tags: ["hit"], publicationYear: 2022),
            MangaItem(id: "n1", title: "Novelty 1", volumeNumber: 1, isFavorite: true, dateAdded: date(300),
                      tags: ["hit"], publicationYear: 2021),
        ]
        let expected = [["t1"], ["n1"], ["s1", "s2"]]
        for order in permutations(books) {
            let snapshot = CatalogComputation.buildSnapshot(
                books: order,
                derived: CatalogComputation.derivedMap(for: order),
                unknownAuthor: "?",
                generation: 0,
                now: date(2000),
            )
            XCTAssertEqual(snapshot.allSeriesGroups.map(\.bookIds), expected)
        }

        let store = makeStore(books)
        func shelf(_ filter: ShelfFilter, _ search: String, _ order: ShelfSortOrder) -> [[[String]]] {
            let sorted = store.filteredBooks(shelfId: nil, filter: filter, searchText: search, sortOrder: order)
            return [
                store.groupIntoSeries(sorted, sortOrder: order).map(\.bookIds),
                store.groupBooks(sorted, by: .series, sortOrder: order).map(\.bookIds),
            ]
        }
        for (filter, search) in [(ShelfFilter.all, ""), (.all, "hit"), (.favorites, ""), (.favorites, "hit")] {
            XCTAssertEqual(shelf(filter, search, .recentlyRead), [expected, expected], "\(filter) \(search)")
        }
        // The other orders still place a series where its first volume was sorted.
        let byFirstVolume = [["s1", "s2"], ["t1"], ["n1"]]
        XCTAssertEqual(shelf(.all, "hit", .yearNewest), [byFirstVolume, byFirstVolume])
        let byDateAdded = [["s1", "s2"], ["n1"], ["t1"]]
        XCTAssertEqual(shelf(.all, "hit", .dateAddedNewest), [byDateAdded, byDateAdded])
    }

    /// The unfiltered default shelf shows the snapshot: read series by last read, the others by date added.
    func testSnapshotSeriesStayOrderedByActivity() {
        let books = [
            MangaItem(id: "old", title: "Old", lastReadDate: date(100), dateAdded: date(10)),
            // A later unread volume does not count as activity once the series has been read.
            MangaItem(id: "old2", title: "Old 2", volumeNumber: 2, dateAdded: date(1000)),
            MangaItem(id: "new", title: "New", dateAdded: date(300)),
            MangaItem(id: "read", title: "Read", lastReadDate: date(500), dateAdded: date(5)),
        ]
        for order in permutations(books) {
            let snapshot = CatalogComputation.buildSnapshot(
                books: order,
                derived: CatalogComputation.derivedMap(for: order),
                unknownAuthor: "?",
                generation: 0,
                now: date(2000),
            )
            XCTAssertEqual(snapshot.allSeriesGroups.map(\.name), ["Read", "New", "Old"])
            XCTAssertEqual(snapshot.discoverTitleGroups.map(\.name), ["New", "Old", "Read"])
            XCTAssertEqual(snapshot.recentlyAdded.map(\.name), ["Old", "New", "Read"])
        }
    }
}

/// Shelf + filter + search + sort combinations with exact results.
@MainActor
final class CatalogFilterMatrixTests: XCTestCase {
    private var store: LibraryStore!

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("matrix-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        // On disk before the manager starts, so its launch scan always finds it.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1]).write(to: directory.appendingPathComponent("d1.epub"))
        store = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
        )
        func date(_ seconds: TimeInterval) -> Date {
            Date(timeIntervalSince1970: seconds)
        }
        store.books = [
            MangaItem(id: "a1", title: "Alpha 1", author: "Carol", currentPage: 3, totalPages: 9, isFavorite: true,
                      lastReadDate: date(50), dateAdded: date(1), shelfIds: ["s"], publicationYear: 2019),
            MangaItem(id: "a2", title: "Alpha 2", author: "Carol B", dateAdded: date(2), shelfIds: ["s"],
                      publicationYear: 2021),
            MangaItem(id: "b1", title: "Beta", author: "Alice", isCompleted: true, isFavorite: true,
                      lastReadDate: date(90), dateAdded: date(5), shelfIds: ["s"], publicationYear: 2020),
            MangaItem(id: "c1", title: "Gamma", isFavorite: true, dateAdded: date(9)),
            MangaItem(id: "d1", title: "Delta", author: "Bob", localFileName: "d1.epub", currentPage: 1, totalPages: 9,
                      lastReadDate: date(20), dateAdded: date(7), shelfIds: ["s"], tags: ["alpha-tag"],
                      publicationYear: 2018),
        ]
    }

    private func ids(
        _ order: ShelfSortOrder,
        _ filter: ShelfFilter = .all,
        search: String = "",
        shelf: String? = nil,
    ) -> [String] {
        store.filteredBooks(shelfId: shelf, filter: filter, searchText: search, sortOrder: order).map(\.id)
    }

    func testEverySortOrder() {
        XCTAssertEqual(ids(.recentlyRead), ["b1", "a1", "d1", "c1", "a2"])
        XCTAssertEqual(ids(.titleAscending), ["a1", "a2", "b1", "d1", "c1"])
        XCTAssertEqual(ids(.titleDescending), ["c1", "d1", "b1", "a2", "a1"])
        XCTAssertEqual(ids(.authorAscending), ["b1", "d1", "a1", "a2", "c1"])
        XCTAssertEqual(ids(.yearNewest), ["a2", "b1", "a1", "d1", "c1"])
        XCTAssertEqual(ids(.yearOldest), ["d1", "a1", "b1", "a2", "c1"])
        XCTAssertEqual(ids(.dateAddedNewest), ["c1", "d1", "b1", "a2", "a1"])
    }

    func testEveryFilter() {
        XCTAssertEqual(ids(.titleAscending, .unread), ["a2", "c1"])
        XCTAssertEqual(ids(.titleAscending, .reading), ["a1", "d1"])
        XCTAssertEqual(ids(.titleAscending, .completed), ["b1"])
        XCTAssertEqual(ids(.titleAscending, .favorites), ["a1", "b1", "c1"])
        XCTAssertEqual(ids(.titleAscending, .downloaded), ["d1"])
    }

    func testSearchCombinedWithEverySortOrder() {
        // Matches two titles and one tag.
        XCTAssertEqual(ids(.recentlyRead, .all, search: " ALPHA "), ["a1", "d1", "a2"])
        XCTAssertEqual(ids(.titleAscending, .all, search: "alpha"), ["a1", "a2", "d1"])
        XCTAssertEqual(ids(.titleDescending, .all, search: "alpha"), ["d1", "a2", "a1"])
        XCTAssertEqual(ids(.authorAscending, .all, search: "alpha"), ["d1", "a1", "a2"])
        XCTAssertEqual(ids(.yearNewest, .all, search: "alpha"), ["a2", "a1", "d1"])
        XCTAssertEqual(ids(.yearOldest, .all, search: "alpha"), ["d1", "a1", "a2"])
        XCTAssertEqual(ids(.dateAddedNewest, .all, search: "alpha"), ["d1", "a2", "a1"])
        XCTAssertEqual(ids(.titleAscending, .all, search: "carol"), ["a1", "a2"])
        XCTAssertEqual(ids(.titleAscending, .all, search: "nothing"), [])
    }

    func testShelfFilterSearchAndSortCombined() {
        XCTAssertEqual(ids(.titleDescending, .reading, search: "alpha", shelf: "s"), ["d1", "a1"])
        XCTAssertEqual(ids(.yearOldest, .favorites, shelf: "s"), ["a1", "b1"])
        XCTAssertEqual(ids(.dateAddedNewest, .unread, search: "alpha", shelf: "s"), ["a2"])
        XCTAssertEqual(ids(.titleAscending, .completed, search: "alpha", shelf: "s"), [])
        XCTAssertEqual(ids(.titleAscending, .all, shelf: "missing"), [])
    }

    /// Every script has to sort before "no author", including kanji (which collates after kana).
    func testUnknownAuthorsAreAlwaysLast() {
        store.books = [
            MangaItem(id: "none", title: "1"),
            MangaItem(id: "kanji", title: "2", author: "龍幸伸"),
            MangaItem(id: "invalid", title: "3", author: "Unknown"),
            MangaItem(id: "kana", title: "4", author: "んだ"),
            MangaItem(id: "latin", title: "5", author: "Zoe"),
        ]
        let sorted = ids(.authorAscending)
        XCTAssertEqual(Set(sorted.prefix(3)), ["kanji", "kana", "latin"])
        XCTAssertEqual(Set(sorted.suffix(2)), ["none", "invalid"])

        let groups = store.groupBooks(store.books, by: .author)
        XCTAssertEqual(groups.count, 4)
        XCTAssertEqual(groups.last?.bookIds, ["none", "invalid"])
    }
}

/// "Recommended" keeps variety and only changes from day to day.
final class CatalogRecommendationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func recommended(_ books: [MangaItem], limit: Int = 60, now: Date? = nil) -> [MangaItem] {
        let derived = CatalogComputation.derivedMap(for: books)
        return CatalogComputation.recommended(
            from: books,
            allGroups: CatalogComputation.seriesGroups(from: books, derived: derived),
            derived: derived,
            limit: limit,
            now: now ?? self.now,
        ).compactMap(\.representativeBook)
    }

    func testAtMostTwoSeriesPerAuthorGenreAndImprint() {
        let kinds: [(name: String, book: (_ key: String, _ index: Int) -> MangaItem)] = [
            ("author", { MangaItem(id: "\($0)\($1)", title: "Series \($0)\($1)x", author: "Author \($0)") }),
            ("genre", { MangaItem(id: "\($0)\($1)", title: "Series \($0)\($1)x", genres: ["Genre \($0)"]) }),
            ("imprint", { MangaItem(id: "\($0)\($1)", title: "Series \($0)\($1)x (\($0)コミックス)") }),
        ]
        for kind in kinds {
            let books = ["P", "Q"].flatMap { key in (0 ..< 5).map { kind.book(key, $0) } }
            let picked = recommended(books).map { String($0.id.prefix(1)) }
            XCTAssertEqual(picked.filter { $0 == "P" }.count, 2, kind.name)
            XCTAssertEqual(picked.filter { $0 == "Q" }.count, 2, kind.name)
        }
    }

    func testLikedAuthorComesFirstAndNeighboursDiffer() {
        let read = MangaItem(id: "read", title: "Finished", author: "Liked", isCompleted: true)
        let unread = ["Liked", "Other"].flatMap { author in
            (0 ..< 3).map { MangaItem(id: "\(author)\($0)", title: "\(author) work \($0)x", author: author) }
        }
        XCTAssertEqual(recommended([read] + unread).map(\.author), ["Liked", "Other", "Liked", "Other"])
        XCTAssertEqual(recommended([read] + unread, limit: 1).map(\.author), ["Liked"])
        XCTAssertTrue(recommended([read] + unread, limit: 0).isEmpty)
    }

    func testSameDayGivesTheSameResultForAnyInputOrder() {
        let books = (0 ..< 40).map { MangaItem(id: "b\($0)", title: "Series \($0)x", author: "Author \($0)") }
        let first = recommended(books, limit: 12).map(\.id)
        XCTAssertEqual(first.count, 12)
        XCTAssertEqual(recommended(books.reversed(), limit: 12).map(\.id), first)
        XCTAssertEqual(recommended(books, limit: 12, now: now.addingTimeInterval(60)).map(\.id), first)
        XCTAssertNotEqual(recommended(books, limit: 12, now: now.addingTimeInterval(86400)).map(\.id), first)
    }
}
