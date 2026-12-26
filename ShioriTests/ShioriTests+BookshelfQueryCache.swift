@testable import Shiori
import ShioriCore
import XCTest

@MainActor
final class BookshelfQueryCacheTests: XCTestCase {
    private func makeKey(
        store: LibraryStore? = nil,
        catalogRevision: Int = 1,
        filter: ShelfFilter = .all,
        searchText: String = "",
        sortOrder: ShelfSortOrder = .recentlyRead,
    ) -> BookshelfQueryCache.Key {
        BookshelfQueryCache.Key(
            catalogRevision: store?.catalog.revision ?? catalogRevision,
            snapshotGeneration: store?.catalog.snapshot.generation ?? 1,
            localFilesRevision: 0,
            shelfId: nil,
            filter: filter,
            searchText: searchText,
            sortOrder: sortOrder,
            grouping: .series,
            stackSeries: true,
        )
    }

    /// Runs every memoized accessor the shelf uses and counts the computations that actually happened.
    private func query(_ cache: BookshelfQueryCache, key: BookshelfQueryCache.Key, computes: inout Int) {
        cache.prepare(key)
        _ = cache.books {
            computes += 1
            return []
        }
        _ = cache.seriesGroups {
            computes += 1
            return []
        }
        _ = cache.categorized {
            computes += 1
            return []
        }
    }

    func testSameKeyComputesExactlyOnce() {
        let cache = BookshelfQueryCache()
        var computes = 0
        for _ in 0 ..< 50 {
            query(cache, key: makeKey(), computes: &computes)
        }
        XCTAssertEqual(computes, 3, "One per accessor")
    }

    func testRowChunkingIsMemoizedPerColumnCount() {
        let cache = BookshelfQueryCache()
        let books = (0 ..< 7).map { MangaItem(id: "b\($0)", title: "T\($0)") }
        var computes = 0
        func rows(_ columns: Int) -> [ShelfRow<MangaItem>] {
            cache.bookRows(columns: columns) {
                computes += 1
                return books
            }
        }
        cache.prepare(makeKey())
        XCTAssertEqual(rows(3).map(\.items.count), [3, 3, 1])
        XCTAssertEqual(rows(3).map(\.id), ["row-b0", "row-b3", "row-b6"])
        XCTAssertEqual(computes, 1)
        XCTAssertEqual(rows(4).count, 2)
        XCTAssertEqual(computes, 2)
    }

    func testChangingSortFilterSearchOrRevisionRecomputesOnce() {
        let cache = BookshelfQueryCache()
        var computes = 0
        query(cache, key: makeKey(), computes: &computes)
        let changes = [
            makeKey(sortOrder: .titleAscending),
            makeKey(filter: .unread, sortOrder: .titleAscending),
            makeKey(filter: .unread, searchText: "猫", sortOrder: .titleAscending),
            makeKey(catalogRevision: 2, filter: .unread, searchText: "猫", sortOrder: .titleAscending),
        ]
        for (index, key) in changes.enumerated() {
            query(cache, key: key, computes: &computes)
            query(cache, key: key, computes: &computes)
            XCTAssertEqual(computes, 3 * (index + 2), "Change \(index)")
        }
    }

    func testPageTurnsInTheSameBookNeverInvalidateTheShelfQuery() async {
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("query-cache-\(UUID().uuidString)")),
            inMemoryStore: true,
        )
        store.books = (0 ..< 20).map { MangaItem(id: "b\($0)", title: "Book \($0)", totalPages: 200) }
        // Opening the book is allowed to invalidate once: it becomes the active, "reading" book.
        store.updateReadingProgress(bookId: "b3", currentPage: 1, totalPages: 200)
        await store.waitForDerivedCaches()

        let cache = BookshelfQueryCache()
        var computes = 0
        query(cache, key: makeKey(store: store), computes: &computes)
        let revision = store.catalog.revision
        let generation = store.catalog.catalogGeneration

        // Mid-book turns only; finishing the book is a status change and does invalidate.
        for page in 2 ... 60 {
            store.updateReadingProgress(bookId: "b3", currentPage: page, totalPages: 200)
            query(cache, key: makeKey(store: store), computes: &computes)
        }
        await store.waitForDerivedCaches()
        query(cache, key: makeKey(store: store), computes: &computes)

        XCTAssertEqual(store.book(id: "b3")?.currentPage, 60, "The turns must really have happened")
        XCTAssertEqual(store.catalog.revision, revision)
        XCTAssertEqual(store.catalog.catalogGeneration, generation)
        XCTAssertEqual(computes, 3)

        // Control: a list-visible change does recompute.
        store.toggleFavorite(bookId: "b5")
        query(cache, key: makeKey(store: store), computes: &computes)
        XCTAssertGreaterThan(store.catalog.catalogGeneration, generation)
        XCTAssertEqual(computes, 6)
    }
}
