@testable import ShioriCore
import XCTest

@MainActor
final class PersistenceFailureTests: XCTestCase {
    private let scope = JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: "http://jf.local:8096")

    private func makeStore(seed: [MangaItem]) async -> LibraryStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiori-persistence-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(),
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
        )
        store.books = seed
        store.saveState()
        await store.flushPendingWrites()
        return store
    }

    /// Reads through a fresh context (the shared main context may cache stale objects).
    private func persisted(_ store: LibraryStore) -> [String: MangaItem] {
        guard let container = store.dataStore?.container else { return [:] }
        let rows = ShioriSwiftDataStore(container: container).fetchAllBooks()
        return Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func persistenceActor(of store: LibraryStore) async throws -> ShioriPersistenceActor {
        let writer = try XCTUnwrap(store.writer)
        return await writer.persistenceActor()
    }

    func testFailedLoadBlocksSyncAndAllWrites() async throws {
        let local = MangaItem(id: "local-1", title: "Local")
        let store = await makeStore(seed: [local])
        store.books = [] // simulate a fresh launch whose load then fails
        try await persistenceActor(of: store).injectFaults(.fetch)

        await store.loadPersistedState()

        XCTAssertTrue(store.persistenceLoadFailed)
        XCTAssertTrue(store.books.isEmpty)
        let outcome = await store.applyJellyfinSnapshot([], scope: scope)
        guard case .failed = outcome else { return XCTFail("expected failed, got \(outcome)") }
        XCTAssertTrue(store.lastSyncFailed)

        store.saveState() // would replace shelves / rows with the empty in-memory library
        await store.flushPendingWrites()
        XCTAssertEqual(Array(persisted(store).keys), ["local-1"])
    }

    func testFailedSaveReportsFailureAndRetriesWithNewerLocalEdits() async throws {
        let store = await makeStore(seed: [MangaItem(id: "local-1", title: "Local")])
        try await persistenceActor(of: store).injectFaults(.save)

        let remote = JellyfinBaseItem(id: "9", name: "New Book", type: "Book", seriesName: "Series")
        let outcome = await store.applyJellyfinSnapshot([remote], scope: scope)

        guard case .failed = outcome else { return XCTFail("expected failed, got \(outcome)") }
        XCTAssertTrue(store.lastSyncFailed)
        let inserted = try XCTUnwrap(store.books.first { $0.jellyfinItemId == "9" })
        XCTAssertNil(persisted(store)[inserted.id], "rolled back: nothing half-written")

        // A local edit made after the failure must win over the carried-over sync row.
        var edited = inserted
        edited.currentPage = 5
        store.writer?.upsertBook(edited)
        try await XCTUnwrap(store.writer).flush()

        let rows = persisted(store)
        XCTAssertEqual(rows[inserted.id]?.currentPage, 5)
        XCTAssertNotNil(rows["local-1"])
        XCTAssertNil(store.writer?.lastWriteError)
    }

    func testChainedDrainCarriesFailedBatchUnderNewerBatch() async throws {
        let store = await makeStore(seed: [])
        let writer = try XCTUnwrap(store.writer)
        try await persistenceActor(of: store).injectFaults(.save)

        writer.upsertBook(MangaItem(id: "a", title: "A v1"))
        writer.upsertBook(MangaItem(id: "gone", title: "Gone"))
        writer.drainNow() // fails
        writer.upsertBook(MangaItem(id: "a", title: "A v2"))
        writer.enqueue { $0.deleteBook(id: "gone") }
        writer.upsertBook(MangaItem(id: "b", title: "B"))
        try await writer.flush() // chained drain applies the carried batch merged under the newer one

        let rows = persisted(store)
        XCTAssertEqual(rows["a"]?.title, "A v2")
        XCTAssertEqual(rows["b"]?.title, "B")
        XCTAssertNil(rows["gone"])
    }

    func testFlushThrowsAndKeepsBatchQueuedUntilRetry() async throws {
        let store = await makeStore(seed: [])
        let writer = try XCTUnwrap(store.writer)
        try await persistenceActor(of: store).injectFaults(.save)

        writer.upsertBook(MangaItem(id: "a", title: "A"))
        do {
            try await writer.flush()
            XCTFail("expected flush to throw")
        } catch {}
        XCTAssertNotNil(writer.lastWriteError)
        XCTAssertTrue(writer.hasPendingWrites)
        XCTAssertNil(persisted(store)["a"])

        try await writer.flush()
        XCTAssertEqual(persisted(store)["a"]?.title, "A")
    }

    func testBatchMergeNewerWinsPerKey() {
        var older = PersistenceBatch()
        older.upsertBook(MangaItem(id: "x", title: "old"))
        older.deleteBook(id: "y")
        older.upsertHistory(ReadingHistoryEntry(bookId: "x", bookTitle: "old", pageIndex: 1, totalPages: 10))
        var newer = PersistenceBatch()
        newer.deleteBook(id: "x")
        newer.upsertBook(MangaItem(id: "y", title: "revived"))
        newer.replaceHistory([])

        older.merge(newer: newer)

        XCTAssertEqual(older.bookDeletes, ["x"])
        XCTAssertEqual(older.bookUpserts["y"]?.title, "revived")
        XCTAssertNil(older.bookUpserts["x"])
        XCTAssertTrue(older.historyUpserts.isEmpty)
        XCTAssertEqual(older.historyReplacement?.count, 0)
    }
}
