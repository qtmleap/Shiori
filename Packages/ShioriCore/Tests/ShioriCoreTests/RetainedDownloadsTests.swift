@testable import ShioriCore
import XCTest

/// "Sign out, keep downloads": only what can be opened stays visible, and the rest comes back with the next login.
@MainActor
final class RetainedDownloadsTests: LibrarySandboxTestCase {
    private func visible(_ store: LibraryStore) -> Set<String> {
        Set(store.books.map(\.id))
    }

    /// Book 1 is downloaded, 2 is not, 3 was once but its file is gone, 4 is downloaded without the row knowing it.
    private func makeSignedInStore(_ sandbox: LibrarySandbox) async throws -> LibraryStore {
        let books = [
            Self.row("1", user: "alice", file: "jf-1.epub"), Self.row("2", user: "alice"),
            Self.row("3", user: "alice", file: "jf-3.epub"), Self.row("4", user: "alice"),
            MangaItem(id: "local", title: "Local"),
        ]
        try await sandbox.seed(.init(
            books: books,
            bookmarks: books.map { ShioriBookmark(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
            history: books.map { ReadingHistoryEntry(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
        ))
        for name in ["jf-1.epub", "jf-4.epub"] {
            try sandbox.writeBookFile(name)
        }
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertEqual(visible(store), ["jf-1", "jf-2", "jf-3", "jf-4", "local"])
        return store
    }

    func testOnlyDownloadedBooksStayVisibleUntilTheNextLogin() async throws {
        let sandbox = try makeSandbox()
        let store = try await makeSignedInStore(sandbox)

        store.signOutKeepingDownloads()

        for library in await [store, sandbox.launchAndLoad()] {
            XCTAssertEqual(visible(library), ["jf-1", "jf-4", "local"])
            XCTAssertEqual(Set(library.hiddenRemoteBooks.keys), ["jf-2", "jf-3"])
            XCTAssertEqual(Set(library.bookmarks.map(\.bookId)), ["jf-1", "jf-4", "local"])
            XCTAssertEqual(Set(library.history.map(\.bookId)), ["jf-1", "jf-4", "local"])
            XCTAssertTrue(library.hasRetainedOfflineLibrary)
        }
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), ["jf-1", "jf-2", "jf-3", "jf-4", "local"])
        XCTAssertTrue(stored.books.allSatisfy { $0.remoteMissingSince == nil }, "the server still lists them")

        for library in await [store, sandbox.launchAndLoad()] {
            signIn(library, "alice")
            XCTAssertEqual(visible(library), ["jf-1", "jf-2", "jf-3", "jf-4", "local"])
            XCTAssertTrue(library.hiddenRemoteBooks.isEmpty)
            XCTAssertEqual(Set(library.bookmarks.map(\.bookId)).count, 5)
            XCTAssertEqual(Set(library.history.map(\.bookId)).count, 5)
        }
    }

    /// Installs from before accounts were separated were never asked what to keep.
    func testUndecidedInstallOffersOnlyDownloadedBooks() async throws {
        for user in ["alice", nil] {
            let sandbox = try makeSandbox()
            let books = [
                Self.row("1", user: user, file: "jf-1.epub"), Self.row("2", user: user),
                Self.row("3", user: user, file: "jf-3.epub"), Self.row("4", user: user),
                MangaItem(id: "local", title: "Local"),
            ]
            try await sandbox.seed(.init(
                books: books,
                bookmarks: books.map { ShioriBookmark(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
            ))
            for name in ["jf-1.epub", "jf-4.epub"] {
                try sandbox.writeBookFile(name)
            }
            let store = await sandbox.launchAndLoad()

            XCTAssertEqual(visible(store), ["jf-1", "jf-4", "local"])
            XCTAssertEqual(Set(store.hiddenRemoteBooks.keys), ["jf-2", "jf-3"])
            XCTAssertEqual(Set(store.bookmarks.map(\.bookId)), ["jf-1", "jf-4", "local"])

            // Follows the files, like the downloads kept on purpose.
            try store.deleteDownloadedFile(for: XCTUnwrap(store.book(id: "jf-4")))
            XCTAssertEqual(visible(store), ["jf-1", "local"])
            try sandbox.writeBookFile("jf-3.epub")
            store.downloadManager.refreshLocalFileIndex()
            await store.downloadManager.refreshTask?.value
            XCTAssertEqual(visible(store), ["jf-1", "jf-3", "local"])

            signIn(store, "alice")
            XCTAssertEqual(visible(store), ["jf-1", "jf-2", "jf-3", "jf-4", "local"], "nothing was lost")
        }
    }

    func testRescanFollowsFilesThatDisappearedOrCameBack() async throws {
        let sandbox = try makeSandbox()
        let store = try await makeSignedInStore(sandbox)
        store.signOutKeepingDownloads()
        func rescan() async {
            store.downloadManager.refreshLocalFileIndex()
            await store.downloadManager.refreshTask?.value
        }

        try FileManager.default.removeItem(at: sandbox.booksDirectory.appendingPathComponent("jf-1.epub"))
        try sandbox.writeBookFile("jf-3.epub")
        await rescan()

        XCTAssertEqual(visible(store), ["jf-3", "jf-4", "local"])
        XCTAssertEqual(Set(store.hiddenRemoteBooks.keys), ["jf-1", "jf-2"])
        XCTAssertEqual(Set(store.bookmarks.map(\.bookId)), ["jf-3", "jf-4", "local"])
    }

    func testDeletingADownloadHidesTheBookOnlyWhileSignedOut() async throws {
        let sandbox = try makeSandbox()
        let store = try await makeSignedInStore(sandbox)
        try store.deleteDownloadedFile(for: XCTUnwrap(store.book(id: "jf-4")))
        XCTAssertTrue(visible(store).contains("jf-4"), "signed in: it can be downloaded again")

        store.signOutKeepingDownloads()
        try store.deleteDownloadedFile(for: XCTUnwrap(store.book(id: "jf-1")))

        XCTAssertEqual(visible(store), ["local"])
        XCTAssertTrue(store.hasRetainedOfflineLibrary, "its data can still be deleted")
        signIn(store, "alice")
        XCTAssertEqual(visible(store), ["jf-1", "jf-2", "jf-3", "jf-4", "local"])
    }
}
