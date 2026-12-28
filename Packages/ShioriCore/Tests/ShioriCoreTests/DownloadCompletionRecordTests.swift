@testable import ShioriCore
import XCTest

/// A finished download is remembered until the library has saved it.
@MainActor
final class DownloadCompletionRecordTests: LibrarySandboxTestCase {
    private struct Unreadable: Error {}
    private var sandbox: LibrarySandbox!

    override func setUp() async throws {
        sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1", user: "alice")]))
        signIn(sandbox.launch(), "alice")
    }

    private var recordsOnDisk: [PersistedDownloadCompletion] {
        DownloadTransferLedger(fileURL: sandbox.ledgerURL).completions
    }

    private func persistedRow() async throws -> MangaItem? {
        try await sandbox.persisted().books.first { $0.id == "jf-1" }
    }

    /// Delivers a finished background transfer and returns once the system was told that it has been handled.
    private func finishTransfer(in store: LibraryStore) async throws {
        let manager = store.downloadManager
        let attempt = PersistedDownloadAttempt(bookId: "jf-1", scope: Self.scope("alice"), quality: .original)
        manager.ledger.begin(attempt)
        try FileManager.default.createDirectory(at: StagedDownload.directory, withIntermediateDirectories: true)
        let url = StagedDownload.temporaryURL()
        let body = try DownloadFixtures.cbz(.red)
        try body.write(to: url)
        let handled = expectation(description: "background events handled")
        manager.registerBackgroundSessionCompletionHandler(identifier: DownloadManager.backgroundSessionIdentifier) {
            handled.fulfill()
        }
        manager.delegateEvents.yield(.finished(
            DownloadTaskReference(taskId: 7, taskDescription: BackgroundTaskMetadata(attempt).taskDescription),
            .success(StagedDownload(url: url, size: Int64(body.count))),
        ))
        manager.delegateEvents.yield(.backgroundEventsFinished)
        await fulfillment(of: [handled], timeout: 60)
        XCTAssertTrue(manager.ledger.activeAttempts.isEmpty)
    }

    func testDownloadThatCouldNotBeSavedIsSavedByTheNextLaunch() async throws {
        let store = await sandbox.launchAndLoad()
        await store.writer?.persistenceActor().injectFaults(.save, count: .max)

        try await finishTransfer(in: store)

        XCTAssertEqual(recordsOnDisk.map(\.bookId), ["jf-1"], "the only trace of the finished download")
        let unsaved = try await persistedRow()
        XCTAssertNil(unsaved?.localFileName)

        let relaunched = await sandbox.launchAndLoad()
        try await waitUntil { relaunched.downloadManager.ledger.completions.isEmpty }
        let saved = try await persistedRow()
        XCTAssertEqual(saved?.localFileName, "jf-1.epub")
        XCTAssertEqual(saved?.totalPages, 2)
        XCTAssertEqual(relaunched.activeBook(id: "jf-1")?.localFileName, "jf-1.epub")
        XCTAssertTrue(recordsOnDisk.isEmpty)
        XCTAssertTrue(relaunched.finalizingDownloads.isEmpty)
    }

    func testDownloadDuringAFailedLaunchIsSavedAfterTheRecovery() async throws {
        let store = await sandbox.launchAndLoad()
        store.books = []
        store.markPersistenceFailed(Unreadable())
        try await finishTransfer(in: store)
        XCTAssertEqual(recordsOnDisk.count, 1)

        let recovered = await store.retryLoadPersistedState()

        XCTAssertTrue(recovered)
        try await waitUntil { store.downloadManager.ledger.completions.isEmpty }
        let saved = try await persistedRow()
        XCTAssertEqual(saved?.localFileName, "jf-1.epub")
    }

    func testSavedOrDeletedDownloadsLeaveNoRecord() async throws {
        let store = await sandbox.launchAndLoad()
        try await finishTransfer(in: store)
        XCTAssertTrue(recordsOnDisk.isEmpty)
        let saved = try await persistedRow()
        XCTAssertEqual(saved?.localFileName, "jf-1.epub")

        await store.writer?.persistenceActor().injectFaults(.save, count: .max)
        try await finishTransfer(in: store)
        XCTAssertEqual(recordsOnDisk.count, 1)
        try store.deleteDownloadedFile(for: XCTUnwrap(store.book(id: "jf-1")))
        XCTAssertTrue(recordsOnDisk.isEmpty, "the next launch must not bring it back")
    }

    /// The row reached the disk with a later write; the file has been optimized since.
    func testRecordOfASavedDownloadChangesNothing() async throws {
        try sandbox.writeBookFile("jf-1.epub")
        var row = Self.row("1", user: "alice", file: "jf-1.epub")
        (row.fileSizeBytes, row.optimizedQuality) = (4, .compact)
        try await sandbox.seed(.init(books: [row]))
        let attempt = PersistedDownloadAttempt(bookId: "jf-1", scope: Self.scope("alice"), quality: .high)
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        ledger.begin(attempt)
        ledger.end(bookId: "jf-1", token: attempt.token, completion: PersistedDownloadCompletion(
            attempt, fileName: "jf-1.epub", appliedQuality: .high,
        ))

        let store = await sandbox.launchAndLoad()

        try await waitUntil { store.downloadManager.ledger.completions.isEmpty }
        XCTAssertEqual(store.activeBook(id: "jf-1")?.optimizedQuality, .compact)
        XCTAssertTrue(recordsOnDisk.isEmpty)
    }

    // MARK: Ledger

    func testLedgerOfAnEarlierVersionIsStillReadable() throws {
        let attempt = PersistedDownloadAttempt(bookId: "jf-1", scope: Self.scope("alice"), quality: .high)
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(attempt), encoding: .utf8))
        let cancelled = UUID()
        let date = Date().timeIntervalSinceReferenceDate
        let old = "{\"activeAttempts\":{\"jf-1\":\(encoded)},\"cancelledTokens\":{\"\(cancelled.uuidString)\":\(date)}}"
        try FileManager.default.createDirectory(
            at: sandbox.ledgerURL.deletingLastPathComponent(), withIntermediateDirectories: true,
        )
        try Data(old.utf8).write(to: sandbox.ledgerURL)

        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)

        XCTAssertTrue(ledger.isCurrentAttempt(bookId: "jf-1", token: attempt.token))
        XCTAssertTrue(ledger.isCancelled(cancelled))
        XCTAssertTrue(ledger.completions.isEmpty)
    }

    func testRecordBelongsToOneAttempt() {
        let ledger = DownloadTransferLedger(fileURL: sandbox.ledgerURL)
        let attempts = (0 ..< 2).map { _ in PersistedDownloadAttempt(bookId: "jf-1", scope: nil, quality: .original) }
        for attempt in attempts {
            ledger.begin(attempt)
            ledger.end(bookId: "jf-1", token: attempt.token, completion: PersistedDownloadCompletion(
                attempt, fileName: "jf-1.epub", appliedQuality: .original,
            ))
        }
        ledger.discardCompletion(bookId: "jf-1", token: attempts[0].token)
        XCTAssertEqual(recordsOnDisk.map(\.token), [attempts[1].token], "a later download replaced it")
        ledger.discardCompletion(bookId: "jf-1", token: attempts[1].token)
        XCTAssertTrue(recordsOnDisk.isEmpty)
    }
}
