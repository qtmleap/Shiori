@testable import ShioriCore
import XCTest

/// Deleting an account's data deletes its files, whatever the file index says, or reports that it could not.
@MainActor
final class AccountFileErasureTests: LibrarySandboxTestCase {
    private let kept = [".jf-10.new.tmp", "jf-10.epub", "jf-2.epub", "local.epub"]

    private func makeLibrary() async throws -> (LibrarySandbox, LibraryStore) {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [
            Self.row("1", user: "alice", file: "jf-1.epub"), Self.row("3", user: "alice"),
            Self.row("2", user: "bob", file: "jf-2.epub"), Self.row("10", user: "bob", file: "jf-10.epub"),
            MangaItem(id: "local", title: "Local", localFileName: "local.epub"),
        ]))
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        await store.downloadManager.refreshTask?.value
        return (sandbox, store)
    }

    func testFilesTheIndexDoesNotKnowAreDeletedBeforeReturning() async throws {
        let (sandbox, store) = try await makeLibrary()
        // A custom name, another extension, an interrupted replacement and an interrupted deletion.
        let hers = ["jf-1.epub", "jf-3.cbz", ".jf-1.\(UUID().uuidString).tmp", ".\(UUID().uuidString).deleted"]
        for name in hers + kept {
            try sandbox.writeBookFile(name)
        }
        XCTAssertFalse(store.downloadManager.cachedFileNames.contains("jf-1.epub"), "the index is outdated")

        try await store.signOutAndClearRemoteAccountData()

        XCTAssertEqual(try sandbox.bookFiles(), kept)
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), ["jf-2", "jf-10", "local"])
    }

    func testIndexAndSizesFollowTheErasure() async throws {
        let (sandbox, store) = try await makeLibrary()
        let manager = store.downloadManager
        for name in ["jf-1.epub", "local.epub"] {
            try sandbox.writeBookFile(name)
        }
        manager.refreshLocalFileIndex()
        await manager.refreshTask?.value
        XCTAssertEqual(manager.downloadedBytes, 8)
        let book = try XCTUnwrap(store.book(id: "jf-1"))
        XCTAssertTrue(manager.isDownloaded(book))

        try manager.eraseLocalFiles(of: [book])

        XCTAssertFalse(manager.isDownloaded(book) || manager.hasLocalFile(book))
        XCTAssertEqual(manager.downloadedBytes, 4)
        XCTAssertEqual(manager.cachedFileNames, ["local.epub"])
        try manager.eraseLocalFiles(of: [book])
        XCTAssertEqual(manager.downloadedBytes, 4, "nothing left to delete is no failure")
    }

    func testLeftoversOfEarlierDeletionsAreReportedToo() async throws {
        let (sandbox, store) = try await makeLibrary()
        try sandbox.writeBookFile(".earlier.deleted")
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sandbox.booksDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.booksDirectory.path) }
        do {
            try await store.signOutAndClearRemoteAccountData()
            XCTFail("a deleted book is still on disk")
        } catch {
            let failure = try XCTUnwrap(error as? LocalFileErasureError)
            XCTAssertTrue(failure.failures.isEmpty)
            XCTAssertNotNil(failure.leftoverError)
        }

        // By now the account has no books left.
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.booksDirectory.path)
        try await store.signOutAndClearRemoteAccountData()
        XCTAssertEqual(try sandbox.bookFiles(), [])
    }

    func testUndeletableFilesAreReportedAndCanBeErasedLater() async throws {
        let (sandbox, store) = try await makeLibrary()
        for name in ["jf-1.epub"] + kept {
            try sandbox.writeBookFile(name)
        }
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sandbox.booksDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.booksDirectory.path) }

        do {
            try await store.signOutAndClearRemoteAccountData()
            XCTFail("a book is still on disk")
        } catch {
            XCTAssertEqual((error as? LocalFileErasureError).map { Array($0.failures.keys) }, ["jf-1"])
            XCTAssertEqual(error.localizedDescription, PersistenceRecoveryError.filesNotErased.localizedDescription)
        }
        XCTAssertFalse(store.jellyfinClient.isConnected)
        XCTAssertTrue(sandbox.credentials.values.isEmpty)
        XCTAssertEqual(store.books.map(\.id), ["local"])
        var stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), ["jf-1", "jf-2", "jf-10", "local"], "the file must stay reachable")

        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.booksDirectory.path)
        try await store.signOutAndClearRemoteAccountData()

        XCTAssertEqual(try sandbox.bookFiles(), kept)
        stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), ["jf-2", "jf-10", "local"])
    }
}
