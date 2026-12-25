@testable import Shiori
import ShioriCore
import UIKit
import XCTest

@MainActor
extension ShioriTests {
    private func makeFeedbackStore(client: JellyfinClient? = nil) -> LibraryStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiori-feedback-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return LibraryStore(
            jellyfinClient: client ?? JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
        )
    }

    private func cloudBook(_ fileExtension: String) -> MangaItem {
        MangaItem(
            id: "jf-\(fileExtension)", title: "Manual", source: .jellyfin, jellyfinItemId: fileExtension,
            fileExtension: fileExtension,
        )
    }

    func testOpeningAnUnsupportedCloudBookNeverStartsADownload() {
        let store = makeFeedbackStore()
        let pdf = cloudBook("pdf")
        let epub = cloudBook("epub")
        store.books = [pdf, epub]
        let opener = BookOpener()
        let toasts = AppToastCenter()
        opener.attach(library: store, toasts: toasts)

        opener.open(bookId: pdf.id)
        XCTAssertEqual(toasts.toast?.message, UnsupportedFormatFeedback.message(for: pdf))
        XCTAssertEqual(toasts.toast?.isError, true)
        XCTAssertNil(opener.pendingOpen)
        XCTAssertNil(opener.readerLaunch)
        XCTAssertFalse(store.downloadManager.progress(for: pdf).isDownloading)

        // A supported book gets past the format gate and stops at the missing login instead.
        opener.open(bookId: epub.id)
        XCTAssertEqual(toasts.toast?.message, String(localized: "Jellyfin サーバーに接続していません"))
    }

    func testAnExpiredLoginStopsDownloadsAndKeepsTheLibrary() {
        let client = JellyfinClient(restorePersistedSession: false)
        client.saveSession(
            JellyfinServerSession(
                serverURL: "http://jf.local:8096", serverName: "Test", serverId: "server", userId: "user",
                username: "reader", deviceId: "d",
            ),
            token: "token",
        )
        client.markAuthenticationExpired()
        XCTAssertTrue(client.isAuthenticationExpired)

        let store = makeFeedbackStore(client: client)
        let epub = cloudBook("epub")
        store.books = [epub]
        let opener = BookOpener()
        let toasts = AppToastCenter()
        opener.attach(library: store, toasts: toasts)
        opener.open(bookId: epub.id)

        XCTAssertEqual(toasts.toast?.message, SyncFeedback.authenticationExpiredMessage)
        XCTAssertNil(opener.pendingOpen)
        XCTAssertFalse(store.downloadManager.progress(for: epub).isDownloading)
        XCTAssertNotNil(store.activeBook(id: epub.id))
    }

    func testUnsupportedFormatMessageNamesTheExtension() {
        XCTAssertTrue(UnsupportedFormatFeedback.message(for: cloudBook("pdf")).contains("PDF"))
    }

    func testOnlyUnfinishedSyncsAreReported() {
        XCTAssertNil(SyncFeedback.errorMessage(for: .completed(JellyfinReconciliationSummary())))
        XCTAssertNil(SyncFeedback.errorMessage(for: .alreadyRunning))
        XCTAssertNil(SyncFeedback.errorMessage(for: .cancelled))
        XCTAssertNotNil(SyncFeedback.errorMessage(for: .notConnected))
        XCTAssertNotNil(SyncFeedback.errorMessage(for: .sessionChanged))
        XCTAssertEqual(SyncFeedback.errorMessage(for: .failed("offline"))?.contains("offline"), true)
    }

    func testRejectedOutboundEditsAreNeverReportedAsSuccess() async throws {
        let partial = JellyfinSyncOutcome.partialSyncFailure(failedOutboundCount: 3, message: "forbidden")
        let message = try XCTUnwrap(SyncFeedback.errorMessage(for: partial))
        XCTAssertTrue(message.contains("3"))
        XCTAssertTrue(message.contains("forbidden"))

        let harness = ConnectionHarness()
        harness.syncOutcome = partial
        let signIn = try await harness.signIn(.password)
        await signIn.value
        XCTAssertEqual(harness.syncFailures, [message])
    }

    func testFailedOptimizationsAreNeverHidden() {
        let partial = OptimizationFeedback.result(optimized: 4, failed: 2, savedBytes: 1000, wasCancelled: false)
        XCTAssertTrue(partial.isError)
        XCTAssertTrue(partial.message.contains("4"))
        XCTAssertTrue(partial.message.contains("2"))

        XCTAssertTrue(OptimizationFeedback.result(optimized: 0, failed: 2, savedBytes: 0, wasCancelled: false).isError)
        XCTAssertTrue(OptimizationFeedback.result(optimized: 1, failed: 2, savedBytes: 0, wasCancelled: true).isError)
        XCTAssertFalse(OptimizationFeedback.result(optimized: 1, failed: 0, savedBytes: 0, wasCancelled: true).isError)
        XCTAssertFalse(OptimizationFeedback.result(optimized: 4, failed: 0, savedBytes: 9, wasCancelled: false).isError)
    }

    func testAnOutstandingWriteFailureIsToldAgainAfterTheReader() {
        let toasts = AppToastCenter()
        PersistenceFeedback.reportOutstandingFailure(nil, to: toasts)
        XCTAssertNil(toasts.toast)

        toasts.show(PersistenceFeedback.writeFailure("disk full"), isError: true)
        toasts.dismiss()
        PersistenceFeedback.reportOutstandingFailure("disk full", to: toasts)
        XCTAssertEqual(toasts.toast?.message, PersistenceFeedback.writeFailure("disk full"))
        XCTAssertEqual(toasts.toast?.isError, true)
    }

    /// The app's toast center lives behind the reader's full-screen cover, so the reader has to show it too.
    func testAToastRaisedWhileReadingIsVisibleInTheReader() async throws {
        let restoreAccessibility = try AutomationAccessibility.enable()
        defer { restoreAccessibility() }
        let fixture = try LockHostFixture(lockEnabled: false)
        addTeardownBlock { @MainActor in await fixture.tearDown() }
        fixture.host(RootView(initialReaderLaunch: ReaderLaunchRequest(book: fixture.book, initialPage: 1)))
        var reader: UIViewController? { fixture.window.rootViewController?.presentedViewController }
        try await waitUntil("reader") { reader?.viewIfLoaded?.window != nil }

        // Raised through the opener, which writes to the same center as a failed save does.
        let message = PersistenceFeedback.writeFailure("disk full")
        fixture.library.onDownloadEvent?(.failed(bookId: "other", message: message))
        try await waitUntil("toast inside the reader") {
            reader.flatMap { presented in
                findAccessibilityElement(in: presented.view) { $0.accessibilityLabel == message }
            } != nil
        }
    }

    func testExpiredLoginReplacesTheSyncError() {
        XCTAssertEqual(
            SyncFeedback.errorMessage(for: .failed("401"), isAuthenticationExpired: true),
            SyncFeedback.authenticationExpiredMessage,
        )
        XCTAssertNil(SyncFeedback.errorMessage(for: .cancelled, isAuthenticationExpired: true))
    }

    func testAnExpiredLoginIsNeverShownAsConnected() {
        XCTAssertEqual(JellyfinConnectionStatus(hasSession: true, isAuthenticationExpired: true), .expired)
        XCTAssertEqual(JellyfinConnectionStatus(hasSession: false, isAuthenticationExpired: true), .expired)
        XCTAssertEqual(JellyfinConnectionStatus(hasSession: true, isAuthenticationExpired: false), .connected)
        XCTAssertEqual(JellyfinConnectionStatus(hasSession: false, isAuthenticationExpired: false), .disconnected)
        XCTAssertFalse(JellyfinClient(restorePersistedSession: false).isAuthenticationExpired)
    }

    func testUserSyncWithoutALoginTellsTheUser() async {
        let store = makeFeedbackStore()
        let toasts = AppToastCenter()
        let outcome = await store.syncJellyfinLibraryReportingFailure(to: toasts)
        XCTAssertEqual(outcome, .notConnected)
        XCTAssertEqual(toasts.toast?.message, SyncFeedback.errorMessage(for: .notConnected))
        XCTAssertEqual(toasts.toast?.isError, true)
    }

    func testFailedFirstSyncIsReportedOnceAndSignInStillFinishes() async throws {
        let harness = ConnectionHarness()
        harness.syncOutcome = .failed("offline")
        let signIn = try await harness.signIn(.password)
        await signIn.value
        XCTAssertEqual(harness.syncFailures, [SyncFeedback.errorMessage(for: .failed("offline"))])
        XCTAssertEqual(harness.completions, 1)
    }

    func testSuccessfulFirstSyncStaysSilent() async throws {
        let harness = ConnectionHarness()
        let signIn = try await harness.signIn(.password)
        await signIn.value
        XCTAssertEqual(harness.syncFailures, [])
        XCTAssertEqual(harness.completions, 1)
    }

    func testFirstSyncFailureIsToldAfterTheScreenWasClosed() async throws {
        let harness = ConnectionHarness()
        harness.syncOutcome = .failed("offline")
        harness.librarySync.holdNext()
        let signIn = try await harness.signIn(.password)
        try await waitUntil("first sync") { harness.librarySync.isHolding }

        harness.model.dismiss()
        harness.librarySync.release()
        await signIn.value
        XCTAssertEqual(harness.syncFailures.count, 1)
        XCTAssertEqual(harness.completions, 0, "A closed screen never reports success")
    }

    func testARepeatedSignInErrorIsAnnouncedAgain() async throws {
        let harness = ConnectionHarness()
        harness.server.passwordError = URLError(.userAuthenticationRequired)
        let first = try await harness.signIn(.password)
        await first.value
        let second = try await harness.signIn(.password)
        await second.value
        XCTAssertEqual(harness.model.errorRevision, 2)
    }

    func testImportNeverClaimsSuccessForUnsavedBooks() {
        let saved = PersistenceFeedback.importResult(count: 2, firstError: nil, writeError: nil)
        XCTAssertFalse(saved.isError)

        let unsaved = PersistenceFeedback.importResult(count: 2, firstError: nil, writeError: "disk full")
        XCTAssertTrue(unsaved.isError)
        XCTAssertEqual(unsaved.message, PersistenceFeedback.writeFailure("disk full"))

        let broken = PersistenceFeedback.importResult(count: 0, firstError: "bad file", writeError: "disk full")
        XCTAssertEqual(broken.message, "bad file")
    }

    func testAWritableStoreReportsNoWriteError() async {
        let store = makeFeedbackStore()
        store.books = [cloudBook("epub")]
        store.saveState()
        await store.flushPendingWrites()
        XCTAssertNil(store.persistenceWriteError)
    }
}
