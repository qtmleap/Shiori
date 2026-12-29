@testable import ShioriCore
import XCTest

/// The catalog counts as sanitized only once the sanitized rows are on disk.
@MainActor
final class SanitizeCommitBarrierTests: LibrarySandboxTestCase {
    private let unsanitized = MangaItem(
        id: "raw", title: "My Series 1巻", seriesName: "books", author: "著者不明",
    )

    private var versionKey: String {
        LibraryStore.sanitizedVersionKey
    }

    private func storedBook(_ sandbox: LibrarySandbox) async throws -> MangaItem {
        let stored = try await sandbox.persisted()
        return try XCTUnwrap(stored.books.first)
    }

    func testSanitizedVersionKeyIsNotSetWhenSanitizeCommitFailsAndRetriesOnNextLaunch() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [unsanitized]))
        let failing = sandbox.launch()
        failing.didPrepareLoadedState = { [weak failing] in
            await failing?.writer?.persistenceActor().injectFaults(.save)
        }
        await failing.waitUntilLoaded()

        XCTAssertNotNil(failing.writer?.lastWriteError, "the sanitize commit did not fail")
        XCTAssertEqual(sandbox.defaults.integer(forKey: versionKey), 0)
        let kept = try await storedBook(sandbox)
        XCTAssertEqual(kept.seriesName, "books")
        XCTAssertEqual(kept.author, "著者不明")

        let store = await sandbox.launchAndLoad()

        XCTAssertFalse(store.persistenceLoadFailed)
        XCTAssertEqual(sandbox.defaults.integer(forKey: versionKey), LibrarySyncPlanner.catalogSchemaVersion)
        let cleaned = try await storedBook(sandbox)
        XCTAssertEqual(cleaned, LibrarySyncPlanner.sanitizeBook(cleaned))
        XCTAssertNotEqual(cleaned.seriesName, "books")
        XCTAssertNil(cleaned.author)
    }

    func testSanitizedVersionKeyIsNotSetWhenLoadTaskIsCancelledBeforeCommit() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [unsanitized]))
        let store = sandbox.launch()
        store.didPrepareLoadedState = { [weak store] in
            store?.loadTask?.cancel()
        }
        await store.waitUntilLoaded()

        XCTAssertEqual(store.loadTask?.isCancelled, true, "the load was not cancelled")
        XCTAssertEqual(sandbox.defaults.integer(forKey: versionKey), 0)
        // Let the queued write finish before the sandbox is removed.
        try await XCTUnwrap(store.writer).flush()
    }

    func testSanitizedVersionKeyIsSetWhenNoBooksNeedSanitization() async throws {
        let sandbox = try makeSandbox()
        let clean = LibrarySyncPlanner.sanitizeBook(MangaItem(id: "clean", title: "Clean"))
        try await sandbox.seed(.init(books: [clean]))
        XCTAssertEqual(sandbox.defaults.integer(forKey: versionKey), 0)

        let store = await sandbox.launchAndLoad()

        XCTAssertFalse(store.persistenceLoadFailed)
        XCTAssertEqual(sandbox.defaults.integer(forKey: versionKey), LibrarySyncPlanner.catalogSchemaVersion)
    }
}
