@testable import ShioriCore
import XCTest

/// The app ended between a transfer's last byte and the ledger entry about its file, or the system lost the transfer.
@MainActor
final class InterruptedTransferTests: XCTestCase {
    private var harness: DownloadHarness!
    private var book: MangaItem!
    private var entry: PersistedDownloadAttempt!

    override func setUp() async throws {
        harness = try DownloadHarness(persistsLedger: true)
        let id = harness.bookId
        book = MangaItem(
            id: id, title: "Book", source: .jellyfin,
            jellyfinItemId: "item-\(id)", jellyfinServerId: "server", jellyfinUserId: "user",
        )
        entry = PersistedDownloadAttempt(
            bookId: id,
            scope: JellyfinLibraryScope(serverId: "server", userId: "user", serverURL: ""),
            quality: .original,
            jellyfinItemId: book.jellyfinItemId,
        )
        DownloadTransferLedger(fileURL: harness.ledgerURL).begin(entry)
    }

    override func tearDown() async throws {
        for name in DownloadManager.stagedFiles(of: entry.token, among: DownloadManager.stagedFileNames()) {
            try? FileManager.default.removeItem(at: StagedDownload.directory.appendingPathComponent(name))
        }
        harness.tearDown()
    }

    private var ledgerOnDisk: [PersistedDownloadAttempt] {
        DownloadTransferLedger(fileURL: harness.ledgerURL).activeAttempts
    }

    /// As `didFinishDownloadingTo` leaves it right before the app ends.
    private func stageFile(pages: Int = 2) throws -> StagedDownload {
        let file = try harness.writeTemporaryFile(DownloadFixtures.cbz(.red, pages: pages))
        return try StagedDownload.stage(file, response: nil, requestURL: nil, token: entry.token)
    }

    /// The system's transfers are not known before `reconcile(survivors:)`.
    private func relaunch() -> LibraryStore {
        let manager = harness.relaunchedManager()
        manager.hasReconciledSurvivors = false
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: manager, inMemoryStore: true)
        store.books = [book]
        return store
    }

    private func nextEvent(of store: LibraryStore, after action: () throws -> Void) async rethrows -> BookDownloadEvent? {
        var events: [BookDownloadEvent] = []
        let ended = expectation(description: "download ended")
        store.onDownloadEvent = {
            events.append($0)
            ended.fulfill()
        }
        try action()
        await fulfillment(of: [ended], timeout: 60)
        return events.first
    }

    private var completion: BookDownloadEvent {
        .completed(bookId: book.id, localURL: harness.booksDirectory.appendingPathComponent("\(book.id).epub"))
    }

    private var reference: DownloadTaskReference {
        DownloadTaskReference(taskId: 77, taskDescription: BackgroundTaskMetadata(entry).taskDescription)
    }

    /// A task of the previous launch that is over, while its events may still be on their way.
    private func completedTask() async throws -> URLSessionDownloadTask {
        let session = URLSession(configuration: .ephemeral)
        addTeardownBlock { session.invalidateAndCancel() }
        let task = try session.downloadTask(with: XCTUnwrap(URL(string: "http://jellyfin.test")))
        task.taskDescription = BackgroundTaskMetadata(entry).taskDescription
        task.cancel()
        try await waitUntil { task.state == .completed }
        return task
    }

    // MARK: File on Disk

    func testDeliveredFilesNameTheirAttempt() async throws {
        let gate = ValidationGate()
        harness.manager.validateBook = { try gate.validate($0) }
        let finished = expectation(description: "finished")
        try harness.start(body: DownloadFixtures.cbz(.red)) { _ in finished.fulfill() }
        try await waitUntil { gate.firstURL != nil }
        let token = try XCTUnwrap(ledgerOnDisk.first).token
        let name = try XCTUnwrap(gate.firstURL).lastPathComponent
        XCTAssertEqual(DownloadManager.stagedFiles(of: token, among: [name, "other.epub"]), [name])
        gate.release.signal()
        await fulfillment(of: [finished], timeout: 60)
    }

    func testUnrecordedFileIsProcessedInsteadOfDownloadedAgain() async throws {
        let file = try stageFile(pages: 3)
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.transferring])
        XCTAssertEqual(
            DownloadManager.orphanedStagedFiles(among: [file.url.lastPathComponent, "old.epub"], attempts: ledgerOnDisk),
            ["old.epub"],
        )
        // A request would fail.
        harness.stub(status: 500, body: Data(), itemId: book.jellyfinItemId)

        let store = relaunch()
        XCTAssertFalse(store.downloadManager.isTransferInFlight(bookId: book.id), "its event may still arrive")
        let event = await nextEvent(of: store) {
            store.downloadManager.reconcile(survivors: [])
            XCTAssertEqual(ledgerOnDisk.map(\.phase), [.staged(fileName: file.url.lastPathComponent)])
            XCTAssertEqual(ledgerOnDisk.map(\.token), [entry.token])
        }

        XCTAssertEqual(event, completion)
        XCTAssertEqual(store.book(id: book.id)?.totalPages, 3)
        XCTAssertEqual(ledgerOnDisk, [])
        try await waitUntil { !FileManager.default.fileExists(atPath: file.url.path) }
    }

    /// The late event must neither end the attempt nor delete the file that is being read.
    func testLateEventForARecoveredFileIsIgnored() async throws {
        let file = try stageFile()
        let gate = ValidationGate()
        let store = relaunch()
        let manager = store.downloadManager
        manager.validateBook = { try gate.validate($0) }
        manager.reconcile(survivors: [])
        try await waitUntil { gate.firstURL != nil }

        manager.handle(.finished(reference, .success(file)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        let duplicate = try stageFile()
        manager.handle(.finished(reference, .success(duplicate)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicate.url.path), "delivered twice")

        let event = await nextEvent(of: store) { gate.release.signal() }
        XCTAssertEqual(event, completion)
    }

    func testSystemIsToldOnlyAfterTheRecoveredFileWasSaved() async throws {
        _ = try stageFile()
        let store = relaunch()
        let manager = store.downloadManager
        let handled = expectation(description: "completion handler")
        var wasInstalled: Bool?
        manager.registerBackgroundSessionCompletionHandler(identifier: DownloadManager.backgroundSessionIdentifier) {
            wasInstalled = store.book(id: self.book.id)?.localFileName != nil
            handled.fulfill()
        }
        manager.handle(.backgroundEventsFinished)
        XCTAssertNil(wasInstalled, "the interrupted transfers are not known yet")
        manager.reconcile(survivors: [])
        await fulfillment(of: [handled], timeout: 60)
        XCTAssertEqual(wasInstalled, true)
    }

    // MARK: Nothing on Disk

    func testLostTransferIsRequestedAgain() async throws {
        try harness.stub(body: DownloadFixtures.cbz(.red), itemId: XCTUnwrap(book.jellyfinItemId))
        // Ended before the first byte of the file was moved.
        try StagedDownload.createDirectory()
        try Data().write(to: StagedDownload.url(for: entry.token))
        let store = relaunch()
        let event = try await nextEvent(of: store) {
            store.downloadManager.reconcile(survivors: [])
            let current = try XCTUnwrap(ledgerOnDisk.first)
            XCTAssertNotEqual(current.token, entry.token, "nothing that still arrives for the old one may end it")
            XCTAssertEqual(current.phase, .transferring)
            XCTAssertNotNil(store.downloadManager.activeTasks[book.id])
        }
        XCTAssertEqual(event, completion)
        XCTAssertEqual(ledgerOnDisk, [])
    }

    /// Without a login nothing can be requested; the download waits for the next one.
    func testLostTransferWaitsForTheLogin() throws {
        let session = try XCTUnwrap(harness.client.session)
        harness.client.signOut()
        let store = relaunch()
        store.downloadManager.reconcile(survivors: [])
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.queued])
        XCTAssertTrue(store.downloadManager.activeTasks.isEmpty)
        try harness.client.saveSession(session, token: "token")
        XCTAssertNotNil(store.downloadManager.activeTasks[book.id])
        store.downloadManager.cancelAllDownloads()
    }

    // MARK: Results Still to Be Delivered

    func testFinishedTaskIsNotRequestedAgainWhileItsResultIsOnTheWay() async throws {
        let store = relaunch()
        try await store.downloadManager.reconcile(survivors: [completedTask()])
        XCTAssertEqual(ledgerOnDisk, [entry])
        let event = try await nextEvent(of: store) {
            try store.downloadManager.handle(.finished(reference, .success(stageFile())))
        }
        XCTAssertEqual(event, completion)
    }

    func testFinishedTaskWithoutAResultIsRequestedAgainAfterTheLastEvent() async throws {
        // Signed out, so that the request is not sent right away.
        harness.client.signOut()
        let store = relaunch()
        try await store.downloadManager.reconcile(survivors: [completedTask()])
        XCTAssertEqual(ledgerOnDisk, [entry])
        store.downloadManager.handle(.backgroundEventsFinished)
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.queued])
    }

    /// Events that were waiting when the app started are handled before the missing transfers are looked for.
    func testWaitingEventsComeBeforeTheRecovery() async throws {
        harness.stub(status: 500, body: Data(), itemId: book.jellyfinItemId)
        let store = relaunch()
        let file = try stageFile()
        let event = await nextEvent(of: store) {
            store.downloadManager.delegateEvents.yield(.finished(reference, .success(file)))
            store.downloadManager.delegateEvents.yield(.survivorsListed([]))
        }
        XCTAssertEqual(event, completion)
        XCTAssertTrue(store.downloadManager.hasReconciledSurvivors)
    }
}
