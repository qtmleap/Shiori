import Observation
@testable import ShioriCore
import XCTest

/// A library that failed to load counts as recovered only once all of it is there.
@MainActor
final class RecoveryPublicationTests: LibrarySandboxTestCase {
    private struct Unreadable: Error {}

    func testFailureStaysInForceUntilTheLibraryIsPublished() async throws {
        let sandbox = try makeSandbox()
        let unsent = PendingRemoteMutation(
            key: .init(serverId: "srv-1", userId: "alice", bookId: "jf-1", field: .favorite),
            jellyfinItemId: "1", generation: 3, updatedAt: Date(), favoriteValue: true,
        )
        try await sandbox.seed(.init(
            books: [Self.row("1", user: "alice"), Self.row("2", user: "alice")],
            pendingMutations: [unsent],
        ))
        let store = await sandbox.launchAndLoad()
        // As a launch that could not read anything leaves it.
        store.books = []
        store.clearOutboxState()
        store.hasHydratedOutbox = false
        store.markPersistenceFailed(Unreadable())
        signIn(store, "alice")
        let gate = FirstCallGate()
        defer { gate.release() }
        store.didPrepareLoadedState = { await gate.pass() }
        var visibleOnRecovery: Set<String>?
        withObservationTracking { _ = store.persistenceLoadFailed } onChange: {
            Task { @MainActor in visibleOnRecovery = Set(store.books.map(\.id)) }
        }

        let retry = Task { await store.retryLoadPersistedState() }
        await fulfillment(of: [gate.reached], timeout: 60)

        XCTAssertTrue(store.persistenceLoadFailed, "nothing is published yet")
        XCTAssertNotNil(store.persistenceLoadErrorMessage)
        XCTAssertEqual(store.writer?.isReadOnly, true)
        XCTAssertFalse(store.hasHydratedOutbox)
        XCTAssertNil(visibleOnRecovery)
        let outcome = await store.applyJellyfinSnapshot([], scope: Self.scope("alice"))
        guard case .failed = outcome else { return XCTFail("reconciled against an empty library: \(outcome)") }
        // Added while nothing can be written.
        let archive = try writeArchive([EPUBFixtures.image("1.png")], named: "New.cbz")
        let imported = try await store.importLocalEPUB(from: archive)
        store.updateReadingProgress(bookId: imported.id, currentPage: 0, totalPages: 5)
        store.upsertBookmark(
            book: imported, pageIndex: 0, totalPages: 1, chapterTitle: nil, note: "kept", ribbonColor: .amber,
        )
        let second = Self.row("2", user: "alice")
        store.catalog.insert([(second, nil)], atFront: false)
        store.toggleFavorite(bookId: second.id)

        gate.release()
        let succeeded = await retry.value
        store.resetOutboxBackoff()

        XCTAssertTrue(succeeded)
        XCTAssertFalse(store.persistenceLoadFailed)
        XCTAssertEqual(store.writer?.isReadOnly, false)
        let everything: Set = ["jf-1", "jf-2", imported.id]
        XCTAssertEqual(visibleOnRecovery, everything, "recovered before the library was there")
        XCTAssertEqual(Set(store.pendingRemoteMutations.keys.map(\.bookId)), ["jf-1", "jf-2"])
        try await XCTUnwrap(store.writer).flush()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), everything)
        XCTAssertEqual(stored.bookmarks.map(\.note), ["kept"])
        XCTAssertEqual(stored.history.map(\.bookId), [imported.id])
        XCTAssertEqual(stored.books.first { $0.id == "jf-2" }?.isFavorite, true)
        XCTAssertEqual(Set(stored.pendingMutations.map(\.key.bookId)), ["jf-1", "jf-2"])
    }
}
