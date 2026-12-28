@testable import ShioriCore
import XCTest

/// P1-2: which transfers survive a relaunch, and when the system may be told that everything was handled.
@MainActor
final class BackgroundDownloadLedgerTests: LibrarySandboxTestCase {
    private var sandbox: LibrarySandbox!
    private let alice = scope("alice")

    override func setUp() async throws {
        sandbox = try makeSandbox()
    }

    /// Only ends a test that hangs, since these waits check an order, not a speed: a virtualized CI runner whose simulator
    /// has just booted has needed more than a minute for a small download that takes under a second locally.
    private static let hangTimeout: TimeInterval = 300

    /// `.original`, so a delivered file is not re-encoded: nothing here is about compression, and HEIC encoding can take
    /// minutes on a virtualized CI runner.
    private func attempt(_ bookId: String, user: String = "alice") -> PersistedDownloadAttempt {
        PersistedDownloadAttempt(
            bookId: bookId, scope: Self.scope(user), quality: .original,
            createdAt: Date(timeIntervalSinceReferenceDate: 700_000_000),
        )
    }

    /// Never started, so nothing but `cancel()` changes its state.
    private func suspendedTask(_ description: String?) throws -> URLSessionDownloadTask {
        let session = URLSession(configuration: .ephemeral)
        addTeardownBlock { session.invalidateAndCancel() }
        let task = try session.downloadTask(with: XCTUnwrap(URL(string: "http://jf.local/Items/1/Download")))
        task.taskDescription = description
        return task
    }

    private func setWritable(_ writable: Bool) throws {
        let directory = sandbox.ledgerURL.deletingLastPathComponent()
        let permissions = writable ? 0o755 : 0o555
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: directory.path)
    }

    private func isCancelled(_ task: URLSessionTask) -> Bool {
        task.state == .canceling || task.state == .completed
    }

    private func makeManager() -> DownloadManager {
        DownloadManager(
            booksDirectory: sandbox.booksDirectory,
            sessionConfiguration: MockJellyfinServer.sessionConfiguration(),
            ledgerURL: sandbox.ledgerURL,
        )
    }

    private func reference(_ attempt: PersistedDownloadAttempt, taskId: Int = 77) -> DownloadTaskReference {
        DownloadTaskReference(taskId: taskId, taskDescription: BackgroundTaskMetadata(attempt).taskDescription)
    }

    private func stagedBook(pages: Int = 2) throws -> StagedDownload {
        try FileManager.default.createDirectory(at: StagedDownload.directory, withIntermediateDirectories: true)
        let url = StagedDownload.temporaryURL()
        let body = try DownloadFixtures.cbz(.red, pages: pages)
        try body.write(to: url)
        return StagedDownload(url: url, size: Int64(body.count))
    }

    // MARK: Ledger

    func testLedgerSurvivesRelaunchesAndForgetsOldTombstones() throws {
        let now = Date()
        let (running, cancelled) = (attempt("running"), attempt("cancelled"))
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.begin(running)
        ledger.begin(cancelled)
        ledger.cancel(bookId: "cancelled", now: now)

        let reloaded = DownloadTransferLedger(fileURL: sandbox.ledgerURL, now: now)
        XCTAssertEqual(reloaded.currentAttempt(bookId: "running", token: running.token), running)
        XCTAssertFalse(reloaded.isCurrentAttempt(bookId: "running", token: UUID()), "superseded")
        XCTAssertFalse(reloaded.isCurrentAttempt(bookId: "cancelled", token: cancelled.token))
        XCTAssertTrue(reloaded.isCancelled(cancelled.token))
        // A tombstone outweighs an entry that reappears.
        reloaded.begin(cancelled)
        XCTAssertFalse(reloaded.isCurrentAttempt(bookId: "cancelled", token: cancelled.token))

        let later = now.addingTimeInterval(DownloadTransferLedger.tombstoneLifetime + 1)
        XCTAssertFalse(DownloadTransferLedger(fileURL: sandbox.ledgerURL, now: later).isCancelled(cancelled.token))

        reloaded.end(bookId: "running", token: UUID())
        XCTAssertTrue(reloaded.isCurrentAttempt(bookId: "running", token: running.token), "another attempt's end")
        reloaded.end(bookId: "running", token: running.token)
        try reloaded.eraseAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.ledgerURL.path))
    }

    func testFailedWriteKeepsTheLastCompleteFile() throws {
        let (running, later) = (attempt("running"), attempt("later"))
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.begin(running)
        XCTAssertNil(ledger.writeError)
        try setWritable(false)
        defer { try? setWritable(true) }

        ledger.begin(later)

        XCTAssertNotNil(ledger.writeError)
        XCTAssertTrue(ledger.isCurrentAttempt(bookId: "later", token: later.token), "still known in memory")
        XCTAssertEqual(DownloadTransferLedger(fileURL: sandbox.ledgerURL).activeAttempts, [running])

        try setWritable(true)
        ledger.retryFailedSave()
        XCTAssertNil(ledger.writeError)
        XCTAssertEqual(DownloadTransferLedger(fileURL: sandbox.ledgerURL).activeAttempts.count, 2)
    }

    func testCancellationTheFileMissedHoldsAfterARelaunch() throws {
        let (kept, cancelled) = (attempt("kept"), attempt("cancelled"))
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.begin(kept)
        ledger.begin(cancelled)
        try setWritable(false)
        defer { try? setWritable(true) }
        ledger.cancel(bookId: "cancelled")
        XCTAssertNotNil(ledger.writeError)

        // The app ends before any retry, and the file still cannot be written.
        let relaunched = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        XCTAssertEqual(relaunched.activeAttempts, [kept])
        XCTAssertTrue(relaunched.isCancelled(cancelled.token))

        try setWritable(true)
        let next = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        XCTAssertNil(next.writeError)
        XCTAssertEqual(next.activeAttempts, [kept])

        // Once the file is up to date, the book can be requested again.
        next.begin(attempt("cancelled"))
        let reloaded = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        XCTAssertEqual(Set(reloaded.activeAttempts.map(\.bookId)), ["kept", "cancelled"])
    }

    func testCancellationCoversAnAttemptOnlyTheFileStillHolds() throws {
        let (finished, replaced) = (attempt("finished"), attempt("replaced"))
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.begin(finished)
        ledger.begin(replaced)
        try setWritable(false)
        defer { try? setWritable(true) }
        ledger.end(bookId: "finished", token: finished.token)
        ledger.enqueue(replaced.requeued())
        XCTAssertNil(ledger.cancel(bookId: "finished"), "over in memory, not in the file")
        ledger.cancel(bookId: "replaced")

        XCTAssertEqual(DownloadTransferLedger(fileURL: sandbox.ledgerURL).activeAttempts, [])
    }

    func testUnreadableLedgerTrustsNothing() throws {
        let running = attempt("running")
        DownloadTransferLedger(fileURL: sandbox.ledgerURL).begin(running)
        try Data("garbage".utf8).write(to: sandbox.ledgerURL)
        XCTAssertFalse(DownloadTransferLedger(fileURL: sandbox.ledgerURL)
            .isCurrentAttempt(bookId: "running", token: running.token))
    }

    func testLedgerAndTaskDescriptionContainNoCredentials() async throws {
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let running = attempt("book")
        store.downloadManager.ledger.begin(running)
        let stored = try String(contentsOf: sandbox.ledgerURL, encoding: .utf8)
        XCTAssertFalse(stored.contains("token-alice"))
        let metadata = BackgroundTaskMetadata(running)
        XCTAssertEqual(BackgroundTaskMetadata(taskDescription: metadata.taskDescription), metadata)
        XCTAssertNil(BackgroundTaskMetadata(taskDescription: "something else"))
        XCTAssertNil(BackgroundTaskMetadata(taskDescription: nil))
    }

    // MARK: Relaunch

    func testRelaunchAdoptsOnlyTransfersThatAreStillWanted() throws {
        let (wanted, cancelled, superseded) = (attempt("wanted"), attempt("cancelled"), attempt("superseded"))
        let previous = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        for entry in [wanted, cancelled, superseded, attempt("superseded")] {
            previous.begin(entry)
        }
        previous.cancel(bookId: "cancelled")

        let manager = makeManager()
        let keep = try suspendedTask(BackgroundTaskMetadata(wanted).taskDescription)
        let drop = try [
            BackgroundTaskMetadata(cancelled).taskDescription,
            BackgroundTaskMetadata(superseded).taskDescription,
            BackgroundTaskMetadata(attempt("unknown")).taskDescription,
            "not ours", nil,
        ].map(suspendedTask)
        manager.reconcile(survivors: [keep] + drop)

        XCTAssertFalse(isCancelled(keep))
        XCTAssertTrue(drop.allSatisfy(isCancelled))
        XCTAssertEqual(Array(manager.activeTasks.keys), ["wanted"])
        XCTAssertTrue(manager.isTransferInFlight(bookId: "wanted"))
        XCTAssertEqual(manager.progress(for: "wanted").state, .downloading(progress: 0))
        XCTAssertEqual(manager.activeDownloadCount, 1)

        manager.cancelDownload(bookId: "wanted")
        XCTAssertTrue(isCancelled(keep))
        XCTAssertTrue(DownloadTransferLedger(fileURL: sandbox.ledgerURL).isCancelled(wanted.token), "written right away")
    }

    func testRelaunchIntoAnotherAccountDropsItsTransfers() async throws {
        let (hers, his) = (attempt("hers"), attempt("his", user: "bob"))
        let previous = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        for entry in [hers, his] {
            previous.begin(entry)
        }
        let first = sandbox.launch()
        signIn(first, "alice")
        previous.begin(hers)
        previous.begin(his)

        let store = await sandbox.launchAndLoad()
        let (kept, dropped) = try (
            suspendedTask(BackgroundTaskMetadata(hers).taskDescription),
            suspendedTask(BackgroundTaskMetadata(his).taskDescription),
        )
        store.downloadManager.reconcile(survivors: [kept, dropped])
        XCTAssertEqual([isCancelled(kept), isCancelled(dropped)], [false, true])

        signIn(store, "bob")
        XCTAssertTrue(isCancelled(kept), "switching accounts ends the previous one's transfers")
        XCTAssertTrue(store.downloadManager.activeTasks.isEmpty)
    }

    func testNewDownloadsWaitForTheReconciliation() async {
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let manager = store.downloadManager
        manager.hasReconciledSurvivors = false
        store.downloadBook(Self.row("1", user: "alice"))
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), ["jf-1"])
        XCTAssertTrue(manager.activeTasks.isEmpty)
        manager.reconcile(survivors: [])
        XCTAssertTrue(manager.pendingQueue.isEmpty)
        XCTAssertEqual(Array(manager.activeTasks.keys), ["jf-1"])
        manager.cancelAllDownloads()
        XCTAssertEqual(manager.activeDownloadCount, 0)
    }

    // MARK: Events of an earlier launch

    func testFinishedTransferOfAnEarlierLaunchIsSavedBeforeTheSystemIsTold() async throws {
        let entry = attempt("jf-1")
        try await sandbox.seed(.init(books: [Self.row("1", user: "alice")]))
        signIn(sandbox.launch(), "alice")
        DownloadTransferLedger(fileURL: sandbox.ledgerURL).begin(entry)

        let store = sandbox.launch()
        XCTAssertFalse(store.isLoaded, "the events arrive before the library is loaded")
        let gate = FirstCallGate()
        let finalize = try XCTUnwrap(store.downloadManager.onBackgroundDownloadCommitted)
        var results: [DownloadCompletionResult] = []
        store.downloadManager.onBackgroundDownloadCommitted = { result in
            results.append(result)
            await gate.pass()
            await finalize(result)
        }
        var opened: [BookDownloadEvent] = []
        store.onDownloadEvent = { opened.append($0) }
        var completions = 0
        var wasSavedInTime: Bool?
        let completed = expectation(description: "completion handler")
        store.downloadManager.registerBackgroundSessionCompletionHandler(
            identifier: DownloadManager.backgroundSessionIdentifier,
        ) {
            completions += 1
            let books = (try? ShioriSwiftDataStore(url: self.sandbox.storeURL).fetchAllBooks()) ?? []
            wasSavedInTime = books.first { $0.id == "jf-1" }?.localFileName == "jf-1.epub"
            completed.fulfill()
        }

        // As the delegate delivers them; `reconcile(survivors:)` has not run for this task.
        try store.downloadManager.delegateEvents.yield(.finished(reference(entry), .success(stagedBook())))
        store.downloadManager.delegateEvents.yield(.backgroundEventsFinished)
        await fulfillment(of: [gate.reached], timeout: Self.hangTimeout)
        XCTAssertEqual(completions, 0, "the book is not saved yet")
        gate.release()
        await fulfillment(of: [completed], timeout: Self.hangTimeout)

        XCTAssertEqual(completions, 1)
        XCTAssertEqual(wasSavedInTime, true)
        XCTAssertEqual(results.map(\.bookId), ["jf-1"])
        XCTAssertEqual(results.map(\.userId), ["alice"])
        XCTAssertEqual(store.activeBook(id: "jf-1")?.totalPages, 2, "taken from the file")
        XCTAssertEqual(opened, try [.completed(bookId: "jf-1", localURL: XCTUnwrap(results.first).localURL)])
        XCTAssertTrue(store.downloadManager.ledger.activeAttempts.isEmpty)
    }

    func testFinishedButCancelledTransferIsDiscarded() async throws {
        let entry = attempt("jf-1")
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.begin(entry)
        ledger.cancel(bookId: "jf-1")
        let manager = makeManager()
        manager.onBackgroundDownloadCommitted = { _ in XCTFail("a cancelled download came back") }
        let staged = try stagedBook()
        let completed = expectation(description: "completion handler")
        manager.registerBackgroundSessionCompletionHandler(identifier: DownloadManager.backgroundSessionIdentifier) {
            completed.fulfill()
        }
        manager.delegateEvents.yield(.progress(reference(entry), fraction: 0.5))
        manager.delegateEvents.yield(.finished(reference(entry), .success(staged)))
        manager.delegateEvents.yield(.failed(reference(entry), URLError(.timedOut)))
        manager.delegateEvents.yield(.backgroundEventsFinished)
        await fulfillment(of: [completed], timeout: 60)

        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.url.path))
        XCTAssertEqual(try sandbox.bookFiles(), [])
        XCTAssertEqual(manager.progress(for: "jf-1").state, .notDownloaded)
    }

    func testOnlyTheOwnInstanceUsesTheBackgroundSession() {
        XCTAssertFalse(makeManager().usesBackgroundSession)
        XCTAssertFalse(DownloadManager(booksDirectory: sandbox.booksDirectory).usesBackgroundSession)
        XCTAssertFalse(DownloadManager().usesBackgroundSession, "unit tests must not share the app's transfers")
    }
}
