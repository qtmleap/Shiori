@testable import ShioriCore
import XCTest

/// Downloads that were waiting for a slot, or for their processing, when the app ended.
@MainActor
final class WaitingDownloadTests: XCTestCase {
    private var harness: DownloadHarness!
    private let scope = JellyfinLibraryScope(serverId: "server", userId: "user", serverURL: "http://jellyfin.test")

    override func setUp() async throws {
        harness = try DownloadHarness(persistsLedger: true)
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func item(_ index: Int) -> MangaItem {
        MangaItem(
            id: "\(harness.bookId)-\(index)", title: "Book \(index)", source: .jellyfin,
            jellyfinItemId: "item-\(harness.bookId)-\(index)", jellyfinServerId: "server", jellyfinUserId: "user",
        )
    }

    private var ledgerOnDisk: [PersistedDownloadAttempt] {
        DownloadTransferLedger(fileURL: harness.ledgerURL).activeAttempts.sorted { $0.createdAt < $1.createdAt }
    }

    /// Launches with `books` in the library. No transfer starts before `reconcile(survivors:)`.
    private func relaunch(_ books: [MangaItem]) -> LibraryStore {
        let manager = harness.relaunchedManager()
        manager.hasReconciledSurvivors = false
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: manager, inMemoryStore: true)
        store.books = books
        return store
    }

    /// The first launch accepts the downloads, but ends before any of them could start.
    private func queueAndTerminate(_ books: [MangaItem], quality: DownloadQuality = .original) {
        harness.manager.hasReconciledSurvivors = false
        for book in books {
            harness.manager.startDownload(item: book, jellyfinClient: harness.client, quality: quality) { _ in
                XCTFail("the first launch is over")
            }
        }
    }

    private func attempt(_ book: MangaItem, user: String = "user") -> PersistedDownloadAttempt {
        PersistedDownloadAttempt(
            bookId: book.id,
            scope: JellyfinLibraryScope(serverId: "server", userId: user, serverURL: ""),
            quality: .original,
            jellyfinItemId: book.jellyfinItemId,
        )
    }

    private func finish(_ store: LibraryStore, _ count: Int) async -> [BookDownloadEvent] {
        var events: [BookDownloadEvent] = []
        let finished = expectation(description: "all downloads ended")
        finished.expectedFulfillmentCount = count
        store.onDownloadEvent = {
            events.append($0)
            finished.fulfill()
        }
        store.downloadManager.reconcile(survivors: [])
        await fulfillment(of: [finished], timeout: 60)
        return events
    }

    // MARK: Queued

    func testQueueSurvivesARelaunchInItsOrder() async throws {
        let books = (0 ..< 5).map(item)
        queueAndTerminate(books, quality: .high)
        let recorded = ledgerOnDisk
        XCTAssertEqual(recorded.map(\.bookId), books.map(\.id))
        XCTAssertTrue(recorded.allSatisfy { $0.phase == .queued && $0.quality == .high && $0.belongs(to: scope) })
        XCTAssertEqual(recorded.map(\.jellyfinItemId), books.map(\.jellyfinItemId))
        for book in books {
            try harness.stub(body: DownloadFixtures.cbz(.red), itemId: XCTUnwrap(book.jellyfinItemId))
        }

        let store = relaunch(books)
        let manager = store.downloadManager
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), books.map(\.id))
        XCTAssertEqual(manager.activeDownloadCount, 5)
        XCTAssertEqual(manager.progress(for: books[4]).state, .downloading(progress: 0))
        XCTAssertTrue(Set(ledgerOnDisk.map(\.token)).isDisjoint(with: recorded.map(\.token)), "new attempts")
        // Asked for again, by the user or by a second login notification.
        store.downloadBook(books[0])
        manager.resumeWaitingDownloads(with: harness.client)
        XCTAssertEqual(manager.pendingQueue.count, 5)

        let events = await finish(store, 5)

        for book in books {
            let url = harness.booksDirectory.appendingPathComponent("\(book.id).epub")
            XCTAssertTrue(events.contains(.completed(bookId: book.id, localURL: url)), book.id)
        }
        XCTAssertTrue(books.allSatisfy { store.book(id: $0.id)?.localFileName == "\($0.id).epub" })
        XCTAssertEqual(ledgerOnDisk, [])
    }

    func testEndedDownloadsAreNotRepeatedByTheNextLaunch() async {
        let (cancelled, failing) = (item(0), item(1))
        queueAndTerminate([cancelled])
        harness.manager.cancelDownload(bookId: cancelled.id)
        XCTAssertEqual(ledgerOnDisk, [])

        harness.stub(status: 500, body: Data("boom".utf8), itemId: failing.jellyfinItemId)
        let store = relaunch([cancelled, failing])
        XCTAssertTrue(store.downloadManager.pendingQueue.isEmpty)
        store.downloadBook(failing)
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.queued])
        let events = await finish(store, 1)
        guard case .failed(bookId: failing.id, _) = events.first else { return XCTFail("\(events)") }
        XCTAssertEqual(ledgerOnDisk, [])
    }

    /// The request is only built when a slot is free; by then the login can be gone.
    func testDownloadWhoseRequestCannotBeBuiltLeavesTheLedger() async {
        queueAndTerminate([item(0)])
        let ledger = DownloadTransferLedger(fileURL: harness.ledgerURL)
        ledger.enqueue(PersistedDownloadAttempt(bookId: item(0).id, scope: scope, quality: .original))
        let events = await finish(relaunch([item(0)]), 1)
        XCTAssertEqual(events, [.failed(bookId: item(0).id, message: JellyfinError.invalidURL.localizedDescription)])
        XCTAssertEqual(ledgerOnDisk, [])
    }

    func testStartedDownloadIsRecordedAsTransfer() {
        harness.manager.startDownload(item: item(0), jellyfinClient: harness.client) { _ in }
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.transferring])
        harness.manager.cancelDownload(bookId: item(0).id)
    }

    /// A task that was created but not started yet, or one of the attempt before the relaunch.
    func testTasksOfWaitingDownloadsAreNotAdopted() throws {
        queueAndTerminate([item(0)])
        let old = try XCTUnwrap(ledgerOnDisk.first)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = try session.downloadTask(with: XCTUnwrap(URL(string: "http://jellyfin.test")))
        task.taskDescription = BackgroundTaskMetadata(old).taskDescription

        let manager = relaunch([item(0)]).downloadManager
        // Without the reconciliation's `continueQueues()`, which would start the request.
        XCTAssertNil(manager.adoptAttempt(BackgroundTaskMetadata(old)))
        manager.handle(.failed(DownloadTaskReference(task), URLError(.cancelled)))
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), [item(0).id], "the late cancellation ended the new attempt")
        let current = try XCTUnwrap(ledgerOnDisk.first)
        XCTAssertNil(manager.adoptAttempt(BackgroundTaskMetadata(current)), "still waiting")
    }

    // MARK: Staged

    func testFinishedTransferIsRecordedUntilItIsProcessed() async throws {
        let gate = ValidationGate()
        harness.manager.validateBook = { try gate.validate($0) }
        let finished = expectation(description: "finished")
        try harness.start(body: DownloadFixtures.cbz(.red)) { _ in finished.fulfill() }
        try await waitUntil { gate.firstURL != nil }

        let recorded = try XCTUnwrap(ledgerOnDisk.first)
        XCTAssertEqual(recorded.phase, try .staged(fileName: XCTUnwrap(gate.firstURL).lastPathComponent))
        XCTAssertEqual(StagedDownload.directory.isExcludedFromBackup, true)
        gate.release.signal()
        await fulfillment(of: [finished], timeout: 60)
        XCTAssertEqual(ledgerOnDisk, [])
    }

    func testStagedFileIsProcessedByTheNextLaunchWithoutARequest() async throws {
        let book = item(0)
        let file = try StagedDownload.make(DownloadFixtures.cbz(.red, pages: 3))
        let entry = attempt(book)
        let ledger = DownloadTransferLedger(fileURL: harness.ledgerURL)
        ledger.begin(entry)
        ledger.stage(bookId: book.id, token: UUID(), fileName: "other.epub")
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.transferring], "another attempt's file")
        ledger.stage(bookId: book.id, token: entry.token, fileName: file.url.lastPathComponent)
        // A request would fail.
        harness.stub(status: 500, body: Data(), itemId: book.jellyfinItemId)

        let store = relaunch([book])
        XCTAssertTrue(store.downloadManager.pendingQueue.isEmpty)
        XCTAssertTrue(store.downloadManager.isTransferInFlight(bookId: book.id))
        let events = await finish(store, 1)

        let installed = harness.booksDirectory.appendingPathComponent("\(book.id).epub")
        XCTAssertEqual(events, [.completed(bookId: book.id, localURL: installed)])
        XCTAssertEqual(store.book(id: book.id)?.totalPages, 3)
        XCTAssertEqual(ledgerOnDisk, [])
        try await waitUntil { !FileManager.default.fileExists(atPath: file.url.path) }
    }

    func testMissingStagedFileIsDownloadedAgain() async throws {
        let book = item(0)
        let entry = attempt(book)
        let ledger = DownloadTransferLedger(fileURL: harness.ledgerURL)
        ledger.begin(entry)
        ledger.stage(bookId: book.id, token: entry.token, fileName: "\(UUID().uuidString).epub")
        try harness.stub(body: DownloadFixtures.cbz(.red), itemId: XCTUnwrap(book.jellyfinItemId))

        let store = relaunch([book])
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.queued])
        let events = await finish(store, 1)

        guard case .completed(bookId: book.id, _) = events.first else { return XCTFail("\(events)") }
    }

    func testOnlyUnreferencedStagedFilesAreLeftovers() {
        var staged = attempt(item(0))
        staged.phase = .staged(fileName: "wanted.epub")
        let leftovers = DownloadManager.orphanedStagedFiles(
            among: ["wanted.epub", "old.epub", "old-opt.epub"], attempts: [staged, attempt(item(1))],
        )
        XCTAssertEqual(leftovers, ["old.epub", "old-opt.epub"])
    }

    // MARK: Accounts

    func testWaitingDownloadsBelongToTheirAccount() throws {
        let (mine, theirs, theirStaged) = (item(0), item(1), item(2))
        let file = try StagedDownload.make(DownloadFixtures.cbz(.red))
        let ledger = DownloadTransferLedger(fileURL: harness.ledgerURL)
        ledger.enqueue(attempt(mine))
        ledger.enqueue(attempt(theirs, user: "other"))
        let staged = attempt(theirStaged, user: "other")
        ledger.begin(staged)
        ledger.stage(bookId: theirStaged.id, token: staged.token, fileName: file.url.lastPathComponent)
        let session = try XCTUnwrap(harness.client.session)
        harness.client.signOut()

        let store = relaunch([mine])
        let manager = store.downloadManager
        XCTAssertTrue(manager.pendingQueue.isEmpty)
        XCTAssertEqual(ledgerOnDisk.count, 3, "the login may just not be readable yet")

        try harness.client.saveSession(session, token: "token")
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), [mine.id])
        XCTAssertEqual(ledgerOnDisk.map(\.bookId), [mine.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path), "nobody else would remove it")

        harness.client.signOut()
        XCTAssertTrue(manager.pendingQueue.isEmpty)
        XCTAssertEqual(ledgerOnDisk, [])
        withExtendedLifetime(store) {}
    }
}
