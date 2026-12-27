import Foundation

// Not `@testable`: this file only compiles while everything the app relies on is public under these exact names.
import ShioriCore
import UIKit
import XCTest

@MainActor
final class PublicAPIContractTests: XCTestCase {
    private let client = JellyfinClient(restorePersistedSession: false)
    private lazy var downloads = DownloadManager(booksDirectory: FileManager.default.temporaryDirectory
        .appendingPathComponent("contract-\(UUID().uuidString)", isDirectory: true))
    private lazy var store = LibraryStore(jellyfinClient: client, downloadManager: downloads, inMemoryStore: true)
    private let book = MangaItem(id: "book", title: "Book")

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: downloads.booksDirectory)
    }

    func testBookRemovalAndImport() async {
        let canRemove: (MangaItem) -> Bool = LibraryStore.canRemoveFromLibrary
        XCTAssertTrue(canRemove(book))
        XCTAssertFalse(store.removeLocalBook(book))
        store.removeLocalBook(book)
        XCTAssertNil(store.activeBook(id: "book"))
        let summary: LocalImportSummary = await store.importLocalBooks(from: [])
        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertNil(summary.firstErrorMessage)
        store.clearReadingHistory()
        let skipped: Int = store.skippedLegacyRecordCount
        XCTAssertEqual(skipped, 0)
    }

    func testDownloads() async throws {
        XCTAssertEqual(DownloadManager.backgroundSessionIdentifier, "jp.qleap.shiori.downloads")
        XCTAssertEqual(DownloadManager.maxConcurrentDownloads, 3)
        XCTAssertEqual(DownloadManager.maxConcurrentProcessing, 1)
        let committed: (@MainActor (DownloadCompletionResult) async -> Void)? = { result in
            _ = (result.bookId, result.localURL, result.appliedQuality, result.serverId, result.userId)
        }
        downloads.onBackgroundDownloadCommitted = committed
        XCTAssertNotNil(downloads.onBackgroundDownloadCommitted)
        var calls = 0
        downloads.registerBackgroundSessionCompletionHandler(identifier: "other", completionHandler: { calls += 1 })
        XCTAssertEqual(calls, 1, "another session's events are none of its business")
        XCTAssertEqual(downloads.lastCommittedQuality(for: "book"), .original)
        store.downloadBooks([])
        downloads.startDownloads(items: [], jellyfinClient: client)
        downloads.cancelDownloads(bookIds: [])
        downloads.cancelAllDownloads()
        downloads.cancelAllDownloads(recordTombstones: false)
        try await downloads.wipeAllDownloadsAndState()

        store.onDownloadEvent = { event in
            switch event {
                case let .completed(bookId, localURL): _ = (bookId, localURL)
                case let .failed(bookId, message): _ = (bookId, message)
            }
        }
        XCTAssertNotNil(store.onDownloadEvent)
    }

    func testFormatsLoginAndFailureReporting() async {
        let ext: String? = book.normalizedFileExtension
        XCTAssertEqual(ext, "epub")
        XCTAssertTrue(book.isSupportedFormat)

        client.markAuthenticationExpired()
        XCTAssertFalse(client.isAuthenticationExpired, "signed out")
        let outcome: JellyfinSyncOutcome = await store.syncJellyfinLibrary()
        XCTAssertEqual(outcome, .notConnected)
        await store.syncJellyfinLibrary()
        XCTAssertFalse(store.hasRetainedOfflineLibrary)

        let writeError: String? = store.persistenceWriteError
        XCTAssertNil(writeError)
        let isSaved: Bool = await store.retryPendingPersistenceWrites()
        XCTAssertTrue(isSaved)

        XCTAssertTrue(store.optimizableBooks(for: .high).isEmpty)
        let summary: LibraryStore.BatchOptimizationSummary = await store.optimizeDownloadedBooks(quality: .high)
        XCTAssertEqual([summary.optimizedCount, summary.unchangedCount, summary.failedCount, summary.skippedCount], [0, 0, 0, 0])
    }

    func testAccountsAndRecovery() async throws {
        let observer: UUID = client.addSessionChangeObserver {}
        client.removeSessionChangeObserver(observer)
        let scope = JellyfinLibraryScope(serverId: "s", userId: "u", serverURL: "http://s")
        XCTAssertTrue(scope.canonicalBookId(forItemId: "1").hasPrefix("jf-"))

        let message: String? = store.persistenceLoadErrorMessage
        let kind: PersistenceFailureKind? = store.persistenceFailureKind
        XCTAssertNil(message)
        XCTAssertNil(kind)
        XCTAssertNotEqual(PersistenceFailureKind.migrationError, .unreadableStore)
        XCTAssertFalse(store.canOfferStoreReset)
        XCTAssertEqual(store.activeSessionRevision, 0)
        let isAvailable = await store.retryLoadPersistedState()
        XCTAssertTrue(isAvailable)
        do {
            try await store.resetCorruptedPersistentStore()
            XCTFail("nothing to reset")
        } catch {}
        store.rebindToCurrentSession()
        store.signOutKeepingDownloads()
        try await store.signOutAndClearRemoteAccountData()
        try await store.performEmergencyLockReset()
    }

    func testCoversAndLock() async {
        XCTAssertNil(client.coverImageURL(itemId: "1"))
        XCTAssertNil(client.coverImageURL(itemId: "1", tag: "t", maxWidth: 100))
        XCTAssertNil(client.coverImageURLRequest(itemId: "1"))
        XCTAssertNil(client.coverImageURLRequest(itemId: "1", tag: "t", maxWidth: 100))
        let request: URLRequest? = nil
        let cover: UIImage? = await CoverImageCache.shared.loadCover(
            bookId: UUID().uuidString,
            imageTag: nil,
            localFileURL: nil,
            remoteRequest: request,
        )
        XCTAssertNil(cover)
        CoverImageCache.shared.clearMemoryCache()
        CoverImageCache.shared.resetForSessionChange()

        let defaults = UserDefaults(suiteName: "contract") ?? .standard
        let lock = AppLockManager(authenticator: LocalAuthenticationEvaluator(), defaults: defaults, clearLegacyPasscode: {})
        let reason: String? = lock.authUnavailableReason
        XCTAssertNil(reason)
        XCTAssertFalse(lock.isAuthUnavailable)
        lock.disableLockAfterDataWipe()
        defaults.removePersistentDomain(forName: "contract")
    }

    func testReading() {
        let ruby = EPUBRubyAnnotation(location: 0, length: 1, reading: "かん")
        XCTAssertEqual([ruby.location, ruby.length], [0, 1])
        XCTAssertEqual(EPUBPageContent.text(title: nil, body: "漢"), .text(title: nil, body: "漢", rubyAnnotations: []))
        XCTAssertNotEqual(EPUBPageContent.text(title: nil, body: "漢"), .text(title: nil, body: "漢", rubyAnnotations: [ruby]))

        store.upsertBookmark(
            book: book, pageIndex: 1, totalPages: 9, chapterTitle: nil, note: "", ribbonColor: .crimson,
        )
        store.upsertBookmark(
            existingId: nil, book: book, pageIndex: 1, totalPages: 9, chapterTitle: nil, chapterProgress: 0.5, note: "",
            ribbonColor: .crimson,
        )
        let mark = store.readingState.bookmark(forBookId: "book", pageIndex: 1) { $0.chapterProgress == 0.5 }
        XCTAssertEqual(mark?.chapterProgress, 0.5)
        XCTAssertEqual(ReadingProgressMath.displayPercent(progress: 0.5, isCompleted: false), 50)
        XCTAssertNil(store.catalog.nextVolume(after: book))
    }
}
