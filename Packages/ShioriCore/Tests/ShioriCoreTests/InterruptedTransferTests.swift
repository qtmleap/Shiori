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
        book = makeBook(id: harness.bookId)
        entry = makeEntry(for: book)
        DownloadTransferLedger(fileURL: harness.ledgerURL).begin(entry)
    }

    override func tearDown() async throws {
        for name in DownloadManager.stagedFiles(of: entry.token, among: DownloadManager.stagedFileNames()) {
            try? FileManager.default.removeItem(at: StagedDownload.directory.appendingPathComponent(name))
        }
        harness.tearDown()
    }

    private func makeBook(id: String) -> MangaItem {
        MangaItem(
            id: id, title: "Book", source: .jellyfin,
            jellyfinItemId: "item-\(id)", jellyfinServerId: "server", jellyfinUserId: "user",
        )
    }

    private func makeEntry(for book: MangaItem) -> PersistedDownloadAttempt {
        PersistedDownloadAttempt(
            bookId: book.id,
            scope: JellyfinLibraryScope(serverId: "server", userId: "user", serverURL: ""),
            quality: .original,
            jellyfinItemId: book.jellyfinItemId,
        )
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
    private func relaunch(with otherBooks: [MangaItem] = []) -> LibraryStore {
        let manager = harness.relaunchedManager()
        manager.hasReconciledSurvivors = false
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: manager, inMemoryStore: true)
        store.books = [book] + otherBooks
        return store
    }

    private func nextEvents(
        _ count: Int = 1,
        of store: LibraryStore,
        after action: () throws -> Void,
    ) async rethrows -> [BookDownloadEvent] {
        var events: [BookDownloadEvent] = []
        let ended = expectation(description: "downloads ended")
        ended.expectedFulfillmentCount = count
        store.onDownloadEvent = {
            events.append($0)
            ended.fulfill()
        }
        try action()
        await fulfillment(of: [ended], timeout: 60)
        return events
    }

    private func completion(of bookId: String? = nil) -> BookDownloadEvent {
        let bookId = bookId ?? book.id
        return .completed(bookId: bookId, localURL: harness.booksDirectory.appendingPathComponent("\(bookId).epub"))
    }

    /// A task of the previous launch that is over, while its events may still be on their way.
    private func completedTask(of attempt: PersistedDownloadAttempt? = nil) async throws -> URLSessionDownloadTask {
        let session = URLSession(configuration: .ephemeral)
        addTeardownBlock { session.invalidateAndCancel() }
        let task = try session.downloadTask(with: XCTUnwrap(URL(string: "http://jellyfin.test")))
        task.taskDescription = BackgroundTaskMetadata(attempt ?? entry).taskDescription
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
        let events = await nextEvents(of: store) {
            store.downloadManager.reconcile(survivors: [])
            XCTAssertEqual(ledgerOnDisk.map(\.phase), [.staged(fileName: file.url.lastPathComponent)])
            XCTAssertEqual(ledgerOnDisk.map(\.token), [entry.token])
        }

        XCTAssertEqual(events, [completion()])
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

        manager.handle(.finished(reference(to: entry), .success(file)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        let duplicate = try stageFile()
        manager.handle(.finished(reference(to: entry), .success(duplicate)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: duplicate.url.path), "delivered twice")

        let events = await nextEvents(of: store) { gate.release.signal() }
        XCTAssertEqual(events, [completion()])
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
        let events = try await nextEvents(of: store) {
            store.downloadManager.reconcile(survivors: [])
            let current = try XCTUnwrap(ledgerOnDisk.first)
            XCTAssertNotEqual(current.token, entry.token, "nothing that still arrives for the old one may end it")
            XCTAssertEqual(current.phase, .transferring)
            XCTAssertNotNil(store.downloadManager.activeTasks[book.id])
        }
        XCTAssertEqual(events, [completion()])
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
        let events = try await nextEvents(of: store) {
            try store.downloadManager.handle(.finished(reference(to: entry), .success(stageFile())))
        }
        XCTAssertEqual(events, [completion()])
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
        let events = await nextEvents(of: store) {
            store.downloadManager.delegateEvents.yield(.finished(reference(to: entry), .success(file)))
            store.downloadManager.delegateEvents.yield(.survivorsListed([]))
        }
        XCTAssertEqual(events, [completion()])
        XCTAssertTrue(store.downloadManager.hasReconciledSurvivors)
    }
}

// MARK: - Cancelled by the System

extension InterruptedTransferTests {
    /// Tasks the manager asked for. They send the plain request, because made-up resume data cannot be resumed.
    @MainActor
    private final class TaskSpy {
        private(set) var created: [(itemId: String?, resumeData: Data?)] = []

        init(_ manager: DownloadManager) {
            manager.makeDownloadTask = { session, request, resumeData in
                self.created.append((request.url?.pathComponents.dropLast().last, resumeData))
                return session.downloadTask(with: request)
            }
        }
    }

    /// What the next launch is told about a transfer that was running when the user force-quit the app.
    private func forceQuit(resumeData: String = "resume-bytes") -> NSError {
        NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled, userInfo: [
            NSURLErrorBackgroundTaskCancelledReasonKey: NSURLErrorCancelledReasonUserForceQuitApplication,
            NSURLSessionDownloadTaskResumeData: Data(resumeData.utf8),
        ])
    }

    /// By default with the current login and origin, the latter spelled differently.
    private func reference(
        to attempt: PersistedDownloadAttempt,
        taskId: Int = 77,
        accessToken: String? = "token",
        requestURL: String = "HTTP://Jellyfin.Test:80/Items",
    ) -> DownloadTaskReference {
        DownloadTaskReference(
            taskId: taskId,
            taskDescription: BackgroundTaskMetadata(attempt).taskDescription,
            accessToken: accessToken,
            requestURL: URL(string: requestURL),
        )
    }

    /// The transfer that follows the cancelled one must be a new request with the current login.
    private func checkResumeDataIsDiscarded(of task: DownloadTaskReference) {
        let manager = relaunch().downloadManager
        let spy = TaskSpy(manager)
        manager.handle(.failed(task, forceQuit()))
        XCTAssertNotNil(manager.pendingResumeDataByBookId[book.id])
        manager.reconcile(survivors: [])
        XCTAssertEqual(spy.created.map(\.resumeData), [nil])
        XCTAssertEqual(manager.activeTasks[book.id].map { DownloadTaskReference($0) }?.accessToken, "token")
        manager.cancelAllDownloads()
    }

    func testResumeDataWithoutTheOriginalCredentialsIsNotReused() {
        checkResumeDataIsDiscarded(of: reference(to: entry, accessToken: nil))
    }

    func testResumeDataForAnotherOriginIsNotReused() {
        checkResumeDataIsDiscarded(of: reference(to: entry, requestURL: "http://jellyfin.test:8096/Items"))
    }

    func testForceQuitCancellationRequeuesActiveBooksAndReusesResumeData() async throws {
        try await checkForceQuit(eventsComeFirst: true)
    }

    func testForceQuitCancellationAfterTheReconciliationRequeuesActiveBooks() async throws {
        try await checkForceQuit(eventsComeFirst: false)
    }

    private func checkForceQuit(eventsComeFirst: Bool) async throws {
        let others = (1 ... 2).map { makeBook(id: "\(book.id)-\($0)") }
        let entries = [entry!] + others.map(makeEntry)
        entries.forEach(DownloadTransferLedger(fileURL: harness.ledgerURL).begin)
        var survivors: [URLSessionDownloadTask] = []
        for entry in entries {
            try harness.stub(body: DownloadFixtures.cbz(.red), itemId: XCTUnwrap(entry.jellyfinItemId))
            try await survivors.append(completedTask(of: entry))
        }
        let store = relaunch(with: others)
        let manager = store.downloadManager
        let spy = TaskSpy(manager)

        let events = await nextEvents(3, of: store) {
            if !eventsComeFirst {
                manager.reconcile(survivors: survivors)
            }
            for (index, entry) in entries.enumerated() {
                manager.handle(.failed(reference(to: entry, taskId: 77 + index), forceQuit(resumeData: entry.bookId)))
            }
            if eventsComeFirst {
                XCTAssertEqual(ledgerOnDisk.map(\.phase), [.queued, .queued, .queued])
                manager.reconcile(survivors: survivors)
            }
            XCTAssertEqual(Set(ledgerOnDisk.map(\.bookId)), Set(entries.map(\.bookId)))
            XCTAssertTrue(Set(ledgerOnDisk.map(\.token)).isDisjoint(with: entries.map(\.token)))
            XCTAssertEqual(ledgerOnDisk.map(\.phase), [.transferring, .transferring, .transferring])
        }

        XCTAssertEqual(spy.created.count, 3)
        for entry in entries {
            let task = spy.created.first { $0.itemId == entry.jellyfinItemId }
            XCTAssertEqual(task?.resumeData, Data(entry.bookId.utf8))
            XCTAssertTrue(events.contains(completion(of: entry.bookId)), "\(events)")
        }
        XCTAssertEqual(ledgerOnDisk, [])
        XCTAssertTrue(manager.systemCancellationRequeueCounts.isEmpty)
    }

    func testForceQuitCancellationWhileSignedOutPersistsQueuedAttemptsForNextLogin() throws {
        let session = try XCTUnwrap(harness.client.session)
        harness.client.signOut()
        let store = relaunch()
        let manager = store.downloadManager
        let spy = TaskSpy(manager)
        manager.handle(.failed(reference(to: entry), forceQuit()))
        manager.reconcile(survivors: [])
        XCTAssertEqual(ledgerOnDisk.map(\.phase), [.queued])
        XCTAssertNotEqual(ledgerOnDisk.first?.token, entry.token)
        XCTAssertTrue(spy.created.isEmpty)

        try harness.client.saveSession(session, token: "another token")
        withExtendedLifetime(store) {
            XCTAssertNotNil(manager.activeTasks[book.id])
            XCTAssertEqual(spy.created.map(\.resumeData), [nil], "it contains the old token")
            XCTAssertTrue(manager.pendingResumeDataByBookId.isEmpty)
        }
        manager.cancelAllDownloads()
    }

    func testExplicitUserCancellationStillDropsAttemptWithoutRequeue() throws {
        let manager = relaunch().downloadManager
        let spy = TaskSpy(manager)
        manager.reconcile(survivors: [])
        let task = try DownloadTaskReference(XCTUnwrap(manager.activeTasks[book.id]))
        manager.cancelDownload(bookId: book.id)
        manager.handle(.failed(task, URLError(.cancelled)))
        XCTAssertEqual(ledgerOnDisk, [])
        XCTAssertFalse(manager.isTransferInFlight(bookId: book.id))
        XCTAssertEqual(manager.progress(for: book).state, .notDownloaded)
        XCTAssertEqual(spy.created.count, 1)
    }

    func testRepeatedSystemCancellationRespectsRetryCap() throws {
        let manager = relaunch().downloadManager
        let spy = TaskSpy(manager)
        manager.reconcile(survivors: [])
        manager.completionHandlers[book.id] = { _ in }
        let limit = DownloadManager.maxSystemCancellationRequeues
        for count in 1 ... limit {
            let token = ledgerOnDisk.first?.token
            try manager.handle(.failed(DownloadTaskReference(XCTUnwrap(manager.activeTasks[book.id])), forceQuit()))
            XCTAssertEqual(ledgerOnDisk.map(\.phase), [.transferring])
            XCTAssertNotEqual(ledgerOnDisk.first?.token, token)
            XCTAssertEqual(spy.created.count, 1 + count)
            XCTAssertEqual(spy.created.last?.resumeData, Data("resume-bytes".utf8))
            XCTAssertNotNil(manager.completionHandlers[book.id], "its caller still waits for the result")
        }
        try manager.handle(.failed(DownloadTaskReference(XCTUnwrap(manager.activeTasks[book.id])), forceQuit()))
        XCTAssertEqual(ledgerOnDisk, [])
        XCTAssertFalse(manager.isTransferInFlight(bookId: book.id))
        XCTAssertEqual(manager.progress(for: book).state, .notDownloaded)
        XCTAssertEqual(spy.created.count, 1 + limit)
        XCTAssertNil(manager.completionHandlers[book.id])
        XCTAssertTrue(manager.systemCancellationRequeueCounts.isEmpty)
    }
}
