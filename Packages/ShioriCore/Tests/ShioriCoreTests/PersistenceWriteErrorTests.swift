@testable import ShioriCore
import XCTest

/// Failed writes are visible, can be retried, and are never reported as a successful import.
@MainActor
final class PersistenceWriteErrorTests: LibrarySandboxTestCase {
    private func failSaves(of store: LibraryStore, count: Int = .max) async {
        await store.writer?.persistenceActor().injectFaults(.save, count: count)
    }

    private func comic(_ name: String) throws -> URL {
        try writeArchive([EPUBFixtures.image("1.png")], named: name)
    }

    func testWriteErrorAppearsAndDisappearsWithTheOutcomeOfTheWrites() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        await store.flushPendingWrites()
        XCTAssertNil(store.persistenceWriteError)
        await failSaves(of: store)

        store.writer?.upsertBook(MangaItem(id: "a", title: "A"))
        let appeared = expectation(description: "observable")
        withObservationTracking { _ = store.persistenceWriteError } onChange: { appeared.fulfill() }
        await store.flushPendingWrites()
        await fulfillment(of: [appeared], timeout: 10)
        XCTAssertNotNil(store.persistenceWriteError)
        let stillFailing = await store.retryPendingPersistenceWrites()
        XCTAssertFalse(stillFailing)
        XCTAssertNotNil(store.persistenceWriteError)

        await failSaves(of: store, count: 0)
        let succeeded = await store.retryPendingPersistenceWrites()
        XCTAssertTrue(succeeded)
        XCTAssertNil(store.persistenceWriteError)
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.map(\.id), ["a"])
    }

    /// Nobody awaits these writes.
    func testFailedBackgroundDrainIsReported() async throws {
        let store = try await makeSandbox().launchAndLoad()
        await failSaves(of: store)
        store.writer?.upsertBook(MangaItem(id: "a", title: "A"))
        store.writer?.drainNow()
        try await waitUntil { store.persistenceWriteError != nil }
    }

    func testReadOnlyDatabaseCannotBeRetried() async throws {
        let store = try await makeSandbox().launchAndLoad()
        store.markPersistenceFailed(PersistenceWriteError.readOnlyStore)
        let isSaved = await store.retryPendingPersistenceWrites()
        XCTAssertFalse(isSaved)
    }

    func testResetDatabaseStartsWithoutAWriteError() async throws {
        let store = try await makeSandbox().launchAndLoad()
        await failSaves(of: store)
        store.writer?.upsertBook(MangaItem(id: "a", title: "A"))
        await store.flushPendingWrites()
        XCTAssertNotNil(store.persistenceWriteError)

        try await store.performEmergencyLockReset()

        XCTAssertNil(store.persistenceWriteError)
        await failSaves(of: store)
        store.writer?.upsertBook(MangaItem(id: "b", title: "B"))
        await store.flushPendingWrites()
        XCTAssertNotNil(store.persistenceWriteError, "the new writer is observed too")
    }

    // MARK: Import

    func testImportIsOnDiskWhenItIsReported() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        // Nothing but the import itself may write the row.
        store.writer?.coalescingDelayNanoseconds = 3_600_000_000_000

        let summary = try await store.importLocalBooks(from: [comic("One.cbz"), comic("Two.cbz")])

        XCTAssertEqual(summary.imported.count, 2)
        XCTAssertNil(summary.firstErrorMessage)
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), Set(summary.imported.map(\.id)))
    }

    func testImportThatCannotBeSavedFailsAndLeavesNothingBehind() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [MangaItem(id: "sample", title: "Sample", source: .sample)]))
        let store = await sandbox.launchAndLoad()
        await store.flushPendingWrites()
        await failSaves(of: store)

        let summary = try await store.importLocalBooks(from: [comic("One.cbz"), comic("Two.cbz")])

        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertNotNil(summary.firstErrorMessage)
        XCTAssertNotNil(store.persistenceWriteError)
        XCTAssertEqual(store.books.map(\.id), ["sample"], "a failed import does not replace the samples")
        try await waitUntil { try sandbox.bookFiles().isEmpty }

        await failSaves(of: store, count: 0)
        let second = try await store.importLocalBooks(from: [comic("One.cbz")])
        XCTAssertEqual(second.imported.count, 1)
        XCTAssertNil(second.firstErrorMessage)
        // The samples were removed after the import had been saved.
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.map(\.id), second.imported.map(\.id), "the first attempt came back")
    }

    func testImportIntoAnUnreadableLibraryIsRefused() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        store.markPersistenceFailed(PersistenceWriteError.readOnlyStore)

        let summary = try await store.importLocalBooks(from: [comic("One.cbz")])

        XCTAssertTrue(summary.imported.isEmpty)
        XCTAssertEqual(summary.firstErrorMessage, LibraryStore.persistenceUnavailableMessage)
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertEqual(try sandbox.bookFiles(), [])
    }
}
