import os
@testable import ShioriCore
import UIKit
import XCTest

@MainActor
final class LibraryLifecycleTests: LibrarySandboxTestCase {
    /// Both the store's own observers and the app's scene report every transition.
    func testEachReturnToTheForegroundIsHandledOnce() async throws {
        let store = try await makeSandbox().launchAndLoad()
        let manager = store.downloadManager
        await manager.refreshTask?.value
        let scans = OSAllocatedUnfairLock(initialState: 0)
        manager.scanLocalFiles = { url in
            scans.withLock { $0 += 1 }
            return await DownloadManager.scanDirectory(url)
        }
        for round in 1 ... 2 {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            store.flushPendingWritesNow()
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            store.handleAppDidBecomeActive()
            await manager.refreshTask?.value
            XCTAssertEqual(scans.withLock { $0 }, round)
        }
    }

    func testFlushRequestsShareOneUntilItBegins() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [MangaItem(id: "book", title: "Book", totalPages: 9)]))
        let store = await sandbox.launchAndLoad()
        store.writer?.coalescingDelayNanoseconds = 3_600_000_000_000
        let first = store.requestFlush()
        XCTAssertEqual(store.requestFlush(), first)
        store.updateReadingProgress(bookId: "book", currentPage: 4, totalPages: 9)
        await first.value
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.first?.currentPage, 4, "changed after the request, but before it began")
        let second = store.requestFlush()
        XCTAssertNotEqual(second, first)
        await second.value
    }

    // MARK: Clearing the history

    func testClearingTheHistoryLeavesEverythingElse() async throws {
        let sandbox = try makeSandbox()
        let limit = ReadingStateStore.historyLimit
        var (books, history): ([MangaItem], [ReadingHistoryEntry]) = ([], [])
        func add(_ id: String, user: String) {
            var book = Self.row(id: id, itemId: id, user: user)
            book.currentPage = 5
            book.lastReadDate = Date(timeIntervalSince1970: 1_700_000_000)
            books.append(book)
            history.append(.init(bookId: id, bookTitle: id, pageIndex: 5, totalPages: 100))
        }
        // More than are shown: the rest must not move up.
        for index in 0 ..< limit + 5 {
            add("a\(index)", user: "alice")
        }
        add("b0", user: "bob")
        let mark = ShioriBookmark(id: "mark", bookId: "a0", bookTitle: "a0", pageIndex: 3, totalPages: 100)
        try await sandbox.seed(.init(books: books, bookmarks: [mark], history: history))
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertEqual(store.history.count, limit)

        store.clearReadingHistory()

        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(store.readingState.allPersistedHistory.map(\.bookId), ["b0"])
        XCTAssertEqual(store.book(id: "a0")?.currentPage, 5)
        XCTAssertEqual(store.readingState(for: "a0").currentPage, 5)
        XCTAssertEqual(store.continueReadingBooks.count, limit + 5)
        XCTAssertEqual(store.bookmarks.map(\.id), ["mark"])
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.history.map(\.bookId), ["b0"])
        XCTAssertEqual(stored.bookmarks.map(\.id), ["mark"])
        XCTAssertEqual(Set(stored.books.map(\.currentPage)), [5])

        signIn(store, "bob")
        XCTAssertEqual(store.history.map(\.bookId), ["b0"])
        signIn(store, "alice")
        XCTAssertTrue(store.history.isEmpty)
    }
}
