import LocalAuthentication
@testable import ShioriCore
import XCTest

/// Erasing everything for users who cannot unlock the app any more.
@MainActor
final class EmergencyResetTests: LibrarySandboxTestCase {
    private struct ErasureFailed: Error {}

    /// Two accounts, local books, files, a backup, the legacy library and a login.
    private func makeFullLibrary() async throws -> (LibrarySandbox, LibraryStore) {
        let sandbox = try makeSandbox()
        let books = [
            Self.row("1", user: "alice", file: "jf-1.epub"), Self.row("2", user: "bob"), Self.row("3", url: "http://other"),
            MangaItem(id: "private", title: "Private", localFileName: "private.epub"),
        ]
        try await sandbox.seed(.init(
            books: books,
            bookmarks: books.map { ShioriBookmark(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
            history: books.map { ReadingHistoryEntry(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
            pendingMutations: [PendingRemoteMutation(
                key: .init(serverId: "srv-1", userId: "bob", bookId: "jf-2", field: .favorite),
                jellyfinItemId: "2", generation: 1, updatedAt: Date(), favoriteValue: true,
            )],
        ))
        for name in ["jf-1.epub", "private.epub", ".hidden.tmp"] {
            try sandbox.writeBookFile(name)
        }
        try Data("{}".utf8).write(to: sandbox.legacyURL)
        let backup = sandbox.backupsDirectory.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        try Data("old library".utf8).write(to: backup.appendingPathComponent("library.sqlite"))
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertFalse(store.books.isEmpty)
        return (sandbox, store)
    }

    private func assertNothingIsLeft(_ sandbox: LibrarySandbox, _ store: LibraryStore) async throws {
        XCTAssertTrue(store.allKnownBooks.isEmpty)
        XCTAssertTrue(store.allSeriesGroups.isEmpty)
        XCTAssertTrue(store.bookmarks.isEmpty && store.history.isEmpty && store.continueReadingBooks.isEmpty)
        XCTAssertTrue(store.readingState.allPersistedBookmarks.isEmpty && store.readingState.allPersistedHistory.isEmpty)
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
        XCTAssertFalse(store.jellyfinClient.isConnected)
        XCTAssertTrue(sandbox.credentials.values.isEmpty)
        XCTAssertNil(sandbox.defaults.data(forKey: JellyfinClient.sessionStorageKey))
        XCTAssertEqual(try sandbox.bookFiles(), [])
        XCTAssertEqual(store.downloadManager.downloadedBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.ledgerURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.legacyURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.backupsDirectory.path))
        XCTAssertGreaterThan(sandbox.cacheErasures, 0)
        let stored = try await sandbox.persisted()
        XCTAssertTrue(stored.books.isEmpty && stored.bookmarks.isEmpty && stored.history.isEmpty)
        XCTAssertTrue(stored.pendingMutations.isEmpty)
    }

    func testEverythingOfEveryAccountIsErased() async throws {
        let (sandbox, store) = try await makeFullLibrary()
        let revision = store.activeSessionRevision

        try await store.performEmergencyLockReset()

        try await assertNothingIsLeft(sandbox, store)
        XCTAssertEqual(store.activeSessionRevision, revision + 1, "one switch, not several")
        XCTAssertFalse(store.persistenceLoadFailed)

        // The library works right away and belongs to whoever signs in next.
        signIn(store, "bob")
        await sync(store, ["1"], as: Self.scope("bob"))
        await store.flushPendingWrites()
        let relaunched = await sandbox.launchAndLoad()
        XCTAssertEqual(relaunched.books.map(\.id), [Self.scope("bob").canonicalBookId(forItemId: "1")])
    }

    func testFailureIsReportedAndCanBeRetried() async throws {
        let (sandbox, store) = try await makeFullLibrary()
        let suite = "lock-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "shiori.lock.enabled")
        let lock = AppLockManager(authenticator: UnavailableAuthenticator(), defaults: defaults, clearLegacyPasscode: {})
        func resetLock() async throws {
            try await store.performEmergencyLockReset()
            lock.disableLockAfterDataWipe()
        }

        // One failure at every stage that can fail.
        sandbox.credentials.setFailures(saves: false, deletes: true)
        do {
            try await resetLock()
            XCTFail("the login is still stored")
        } catch {}
        XCTAssertTrue(lock.isLocked && lock.isLockEnabled)
        XCTAssertNil(store.activeBook(id: "jf-1"), "signed out, so the account's books may not be shown")

        sandbox.credentials.setFailures(saves: false, deletes: false)
        sandbox.cacheErasureError = ErasureFailed()
        do {
            try await resetLock()
            XCTFail("caches are still there")
        } catch {
            XCTAssertTrue(error is ErasureFailed)
        }
        XCTAssertTrue(lock.isLocked && lock.isLockEnabled)
        XCTAssertNotNil(store.writer, "the library stays usable")

        sandbox.cacheErasureError = nil
        try await resetLock()
        XCTAssertFalse(lock.isLocked || lock.isLockEnabled)
        try await assertNothingIsLeft(sandbox, store)
    }

    func testUndeletableFilesAreReported() async throws {
        let (sandbox, store) = try await makeFullLibrary()
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: sandbox.booksDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.booksDirectory.path) }
        do {
            try await store.performEmergencyLockReset()
            XCTFail("books are still on disk")
        } catch {}
        XCTAssertFalse(try sandbox.bookFiles().isEmpty)
    }

    func testUnreadableDatabaseIsErasedToo() async throws {
        let sandbox = try makeSandbox()
        try Data(repeating: 0xA5, count: 8192).write(to: sandbox.storeURL)
        let store = await sandbox.launchAndLoad()
        XCTAssertTrue(store.persistenceLoadFailed)
        try await store.performEmergencyLockReset()
        XCTAssertFalse(store.persistenceLoadFailed)
        let stored = try await sandbox.persisted()
        XCTAssertTrue(stored.books.isEmpty)
    }

    func testImportThatStartedBeforeTheErasureLeavesNothingBehind() async throws {
        let (sandbox, store) = try await makeFullLibrary()
        let archive = try writeArchive([EPUBFixtures.image("1.png")], named: "Late.cbz")
        let importing = Task { try await store.importLocalEPUB(from: archive) }
        while store.runningImports.isEmpty {
            await Task.yield()
        }
        try await store.performEmergencyLockReset()
        let result = await importing.result
        // Either it was erased right after it finished, or it noticed the erasure.
        if case let .failure(error) = result {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(try sandbox.bookFiles(), [])
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertTrue(store.runningImports.isEmpty)
        let stored = try await sandbox.persisted()
        XCTAssertTrue(stored.books.isEmpty)
    }
}

/// A device without a passcode.
@MainActor
struct UnavailableAuthenticator: BiometricAuthEvaluating {
    let biometryType = LABiometryType.none

    nonisolated init() {}

    func unavailableReason() -> String? {
        "no passcode"
    }

    func evaluate(reason _: String) async throws -> Bool {
        true
    }
}
