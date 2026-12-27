@testable import ShioriCore
import XCTest

/// Operations on many books cost one reindex and one ledger write, not one per book.
@MainActor
final class BatchOperationTests: LibrarySandboxTestCase {
    private var sandbox: LibrarySandbox!

    override func setUp() async throws {
        sandbox = try makeSandbox()
    }

    private func books(_ ids: String...) -> [MangaItem] {
        ids.map { MangaItem(id: $0, title: $0) }
    }

    // MARK: Catalog

    func testBatchInsertKeepsTheOrderAndInvalidatesOnce() async {
        let catalog = CatalogStore()
        catalog.insert(books("a", "b"), atFront: true)
        let (generation, revision) = (catalog.catalogGeneration, catalog.revision)

        catalog.insert(books("c", "a", "d", "c"), atFront: true)

        XCTAssertEqual(catalog.books.map(\.id), ["c", "d", "a", "b"], "known and repeated IDs are skipped")
        XCTAssertEqual(catalog.catalogGeneration, generation + 1)
        XCTAssertEqual(catalog.revision, revision + 1)
        catalog.insert(books("e", "f"), atFront: false)
        XCTAssertEqual(catalog.books.map(\.id), ["c", "d", "a", "b", "e", "f"])
        for id in ["a", "b", "c", "d", "e", "f"] {
            catalog.update(id: id) { $0.currentPage = 7 }
            XCTAssertEqual(catalog.books.first { $0.id == id }?.currentPage, 7, "index of \(id)")
        }
        await catalog.waitForDerivedCaches()
        XCTAssertEqual(catalog.allSeriesGroups.count, 6)
        catalog.insert([MangaItem](), atFront: true)
        catalog.insert(books("a"), atFront: true)
        XCTAssertEqual(catalog.catalogGeneration, generation + 2, "nothing new")
    }

    func testImportOfSeveralFilesInvalidatesTheCatalogOnce() async throws {
        let store = await sandbox.launchAndLoad()
        let existing = try await store.importLocalEPUB(from: comic("Existing"))
        let generation = store.catalog.catalogGeneration

        let summary = try await store.importLocalBooks(from: ["One", "Two", "Three"].map(comic))

        XCTAssertEqual(summary.imported.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(store.catalog.catalogGeneration, generation + 1)
        XCTAssertEqual(store.books.map(\.title), ["Three", "Two", "One", existing.title], "latest first")
        for book in summary.imported {
            XCTAssertNotNil(store.readingState.existingState(for: book.id))
            XCTAssertNotNil(store.catalog.derived(forBookId: book.id))
        }
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.count, 4)
    }

    func testErasureDuringABatchImportEndsTheWholeBatch() async throws {
        let store = await sandbox.launchAndLoad()
        let urls = try (0 ..< 6).map { try comic("Book \($0)") }
        let importing = Task { await store.importLocalBooks(from: urls) }
        while store.downloadManager.cachedFileNames.isEmpty {
            await Task.yield()
        }
        try await store.performEmergencyLockReset()
        let summary = await importing.value

        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertNotNil(summary.firstErrorMessage)
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertEqual(try sandbox.bookFiles(), [])
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertTrue(stored.books.isEmpty)
    }

    private func comic(_ name: String) throws -> URL {
        try writeArchive([EPUBFixtures.image("1.png")], named: "\(name).cbz")
    }

    // MARK: Ledger

    private func attempts(_ count: Int) -> [PersistedDownloadAttempt] {
        (0 ..< count).map { PersistedDownloadAttempt(bookId: "book-\($0)", scope: Self.scope("alice"), quality: .high) }
    }

    func testLedgerRecordsAndCancelsABatchWithOneWriteEach() {
        let batch = attempts(20)
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.enqueue(batch)
        XCTAssertEqual(ledger.writeCount, 1)
        let reloaded = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        XCTAssertEqual(Set(reloaded.activeAttempts.map(\.token)), Set(batch.map(\.token)))
        XCTAssertTrue(reloaded.activeAttempts.allSatisfy { $0.phase == .queued })

        let cancelled = ledger.cancel(bookIds: Set(batch.dropFirst(5).map(\.bookId)).union(["unknown"]))
        XCTAssertEqual(cancelled.count, 15)
        XCTAssertEqual(ledger.writeCount, 2)
        let after = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        XCTAssertEqual(Set(after.activeAttempts.map(\.bookId)), Set(batch.prefix(5).map(\.bookId)))
        XCTAssertTrue(batch.dropFirst(5).allSatisfy { after.isCancelled($0.token) })

        ledger.enqueue([])
        XCTAssertTrue(ledger.cancel(bookIds: ["unknown"]).isEmpty)
        XCTAssertTrue(ledger.cancel(bookIds: []).isEmpty)
        XCTAssertEqual(ledger.writeCount, 2, "nothing changed")
    }

    func testBatchCancellationTheFileMissedHoldsAfterARelaunch() throws {
        let batch = attempts(3)
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.enqueue(batch)
        let directory = sandbox.ledgerURL.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory) }

        ledger.cancel(bookIds: ["book-0", "book-2"])

        XCTAssertNotNil(ledger.writeError)
        XCTAssertEqual(DownloadTransferLedger(fileURL: sandbox.ledgerURL).activeAttempts.map(\.bookId), ["book-1"])
    }

    // MARK: Downloads

    func testManyDownloadsAreQueuedResumedAndCancelledWithOneWriteEach() async {
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let manager = store.downloadManager
        // Nothing starts, which would be recorded as well.
        manager.hasReconciledSurvivors = false
        let items = (0 ..< 30).map { Self.row("\($0)", user: "alice") }
        let ids = items.map(\.id)
        let writes = manager.ledger.writeCount

        store.downloadBooks(items + items.prefix(3))
        store.downloadBooks(items)

        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), ids, "in order, and none twice")
        XCTAssertEqual(manager.activeDownloadCount, 30)
        XCTAssertEqual(manager.ledger.writeCount, writes + 1)

        let next = sandbox.launch().downloadManager
        XCTAssertEqual(next.pendingQueue.map(\.attempt.bookId), Array(ids.dropFirst(3)), "three have started")
        next.cancelAllDownloads()

        manager.cancelDownloads(bookIds: Set(ids.dropFirst(2)))
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), Array(ids.prefix(2)))
        XCTAssertEqual(manager.ledger.writeCount, writes + 2)
        XCTAssertEqual(manager.progress(for: items[5]).state, .notDownloaded)
        manager.cancelAllDownloads()
        XCTAssertEqual(manager.activeDownloadCount, 0)
        XCTAssertEqual(manager.ledger.writeCount, writes + 3)
    }

    func testInvalidItemsFailWithoutHoldingUpTheOthers() async {
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let manager = store.downloadManager
        manager.hasReconciledSurvivors = false
        var failed: [String] = []
        manager.startDownloads(
            items: [MangaItem(id: "local", title: "Local"), Self.row("1", user: "alice")],
            jellyfinClient: store.jellyfinClient,
        ) { bookId, _ in failed.append(bookId) }
        XCTAssertEqual(failed, ["local"])
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), ["jf-1"])
        manager.cancelAllDownloads()
    }
}
