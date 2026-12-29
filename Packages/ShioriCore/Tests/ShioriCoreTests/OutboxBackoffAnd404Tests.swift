@testable import ShioriCore
import XCTest

/// "Not found" never discards an edit by itself, and every edit is retried on its own account.
@MainActor
final class OutboxBackoffAnd404Tests: MockDeviceTestCase {
    private func key(_ itemId: String) -> PendingRemoteMutationKey {
        PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: "jf-\(itemId)", field: .favorite)
    }

    /// Signed in, with an unsent favorite of each book that was made before.
    private func makeDeviceWithUnsentFavorites(_ server: MockJellyfinServer, _ ids: [String]) async throws -> MockDevice {
        let device = try await makeDevice(server, books: ids.map { MockDevice.book($0, server: server) })
        for id in ids {
            device.store.toggleFavorite(bookId: "jf-\(id)")
        }
        device.signIn()
        return device
    }

    private func scope(_ server: MockJellyfinServer) -> JellyfinLibraryScope {
        JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: server.url)
    }

    // MARK: HTTP 404

    func testProxy404RetainsMutationWithRecencyCheckAndRetriesWhenServerRecovers() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1"])
        let store = device.store
        server.setStatus(404, itemId: "1")

        let refused = await store.flushPendingRemoteMutations()
        XCTAssertEqual(refused, RemoteOutboxFlushResult(attempted: 1, failed: 1, dropped: 0))
        XCTAssertEqual(store.pendingRemoteMutations[key("1")]?.favoriteValue, true)
        XCTAssertTrue(store.requiresRecencyCheckKeys.contains(key("1")))
        XCTAssertNotNil(store.outboxBackoffTask)
        try await XCTUnwrap(store.writer).flush()
        XCTAssertEqual(device.persistedOutbox.map(\.key), [key("1")])

        server.setStatus(nil, itemId: "1")
        let result = await store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, succeeded: 1))
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
        XCTAssertTrue(store.unverifiedNotFoundGenerations.isEmpty)
        XCTAssertNil(store.outboxBackoffTask)
        try await XCTUnwrap(store.writer).flush()
        XCTAssertTrue(device.persistedOutbox.isEmpty)
    }

    func test404DoesNotHeadOfLineBlockOtherBooksInFlush() async throws {
        let server = makeServer(["1": .init(), "2": .init(), "3": .init()])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1", "2", "3"])
        server.setStatus(404, itemId: "1")

        let result = await device.store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 3, succeeded: 2, failed: 1, dropped: 0))
        XCTAssertEqual(server.writes.map(\.itemId), ["1", "2", "3"])
        XCTAssertEqual(server.item("2")?.isFavorite, true)
        XCTAssertEqual(server.item("3")?.isFavorite, true)
        XCTAssertEqual(device.store.pendingRemoteMutations.keys.map(\.bookId), ["jf-1"])
        XCTAssertEqual(Set(device.store.outboxRetryState.keys), [key("1")])
        XCTAssertNotNil(device.store.outboxBackoffTask, "later successes leave its retry alone")
    }

    func testVerifiedFullSnapshotAbsenceDrops404MutationForRemoteAndDownloadedBooks() async throws {
        // The server knows neither book any more.
        let server = makeServer([:])
        let device = try await makeDevice(server, books: [MockDevice.book("2", server: server)])
        let store = device.store
        device.signIn()
        store.catalog.insert([MockDevice.book("1", server: server)], atFront: false)
        for id in ["1", "2"] {
            store.toggleFavorite(bookId: "jf-\(id)")
        }
        let refused = await store.flushPendingRemoteMutations()
        XCTAssertEqual(refused, RemoteOutboxFlushResult(attempted: 2, failed: 2))
        XCTAssertEqual(Set(store.pendingRemoteMutations.keys), [key("1"), key("2")])

        guard case let .completed(summary) = await store.reconcileJellyfinLibrary() else {
            return XCTFail("nothing is left to be sent")
        }
        XCTAssertEqual(summary.hidden, 1)
        XCTAssertEqual(summary.keptLocal, 1)
        XCTAssertNotNil(store.hiddenRemoteBook(id: "jf-1"))
        XCTAssertNotNil(store.book(id: "jf-2"), "downloaded")
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
        XCTAssertTrue(store.unverifiedNotFoundGenerations.isEmpty)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
        XCTAssertTrue(store.outboxRetryState.isEmpty)
        XCTAssertNil(store.outboxBackoffTask)
    }

    func testVerifiedFullSnapshotContaining404ItemRetainsMutationForRetry() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1"])
        let store = device.store
        server.setStatus(404, itemId: "1")
        await store.flushPendingRemoteMutations()
        XCTAssertNotNil(store.unverifiedNotFoundGenerations[key("1")])

        server.setStatus(nil, itemId: "1")
        server.hold("FavoriteItems")
        let listing = try await device.client.fetchAllBooks()
        guard case .completed = await store.applyJellyfinSnapshot(listing, scope: scope(server)) else {
            return XCTFail("sync failed")
        }
        XCTAssertEqual(store.pendingRemoteMutations[key("1")]?.favoriteValue, true)
        XCTAssertNil(store.unverifiedNotFoundGenerations[key("1")])
        XCTAssertEqual(store.book(id: "jf-1")?.isFavorite, true, "the listing does not undo it")

        // Sent again right after the listing, long before the timer.
        server.release()
        try await waitUntil { store.pendingRemoteMutations.isEmpty }
        XCTAssertEqual(server.item("1")?.isFavorite, true)
    }

    func test404OfAListedItemMakesTheSyncAPartialFailure() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1"])
        server.setStatus(404, itemId: "1")
        guard case .partialSyncFailure(failedOutboundCount: 1, _) = await device.store.reconcileJellyfinLibrary() else {
            return XCTFail("the edit was not sent")
        }
        XCTAssertNotNil(device.store.pendingRemoteMutations[key("1")])
        XCTAssertEqual(device.persistedOutbox.map(\.key), [key("1")])
    }

    func testListingWithoutTheItemKeepsAnEditThatNeverGotA404() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1"])
        guard case .completed = await device.store.applyJellyfinSnapshot([], scope: scope(server)) else {
            return XCTFail("sync failed")
        }
        XCTAssertNotNil(device.store.pendingRemoteMutations[key("1")])
        XCTAssertEqual(device.persistedOutbox.map(\.key), [key("1")])
    }

    /// Starts a sync whose listing (as of now) is withheld until `server.release()`.
    private func startDelayedSync(_ device: MockDevice) async throws -> Task<JellyfinSyncOutcome, Never> {
        let server = device.server
        server.hold("Items")
        let sync = Task { await device.store.reconcileJellyfinLibrary() }
        try await waitUntil { server.calls.contains { $0.endpoint == "Items" } }
        return sync
    }

    func testDelayedListingKeepsAnEditThatGotIts404WhileTheListingWasInFlight() async throws {
        let server = makeServer([:])
        let device = try await makeDevice(server, books: [MockDevice.book("1", server: server)])
        let store = device.store
        store.outboxBackoffDelays = [.seconds(600)]
        device.signIn()
        let sync = try await startDelayedSync(device)

        store.toggleFavorite(bookId: "jf-1")
        await store.flushPendingRemoteMutations()
        try await waitUntil { store.unverifiedNotFoundGenerations[key("1")] == 1 }

        server.release()
        guard case .completed = await sync.value else { return XCTFail("sync failed") }
        XCTAssertEqual(store.pendingRemoteMutations[key("1")]?.favoriteValue, true)
        XCTAssertEqual(store.unverifiedNotFoundGenerations[key("1")], 1, "left to the next listing")
        XCTAssertEqual(device.persistedOutbox.map(\.key), [key("1")])

        // The 404 was temporary: the edit still arrives.
        server.update("1") { $0.isFavorite = false }
        await store.flushPendingRemoteMutations()
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
    }

    func testDelayedListingKeepsANewerEditThanTheOneWithA404BeforeIt() async throws {
        let server = makeServer([:])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1"])
        let store = device.store
        store.outboxBackoffDelays = [.seconds(600)]
        let sync = try await startDelayedSync(device)
        XCTAssertEqual(store.unverifiedNotFoundGenerations[key("1")], 1)

        store.toggleFavorite(bookId: "jf-1")
        await store.flushPendingRemoteMutations()
        try await waitUntil { store.unverifiedNotFoundGenerations[key("1")] == 2 }

        server.release()
        _ = await sync.value
        XCTAssertEqual(store.pendingRemoteMutations[key("1")]?.favoriteValue, false)
        XCTAssertEqual(device.persistedOutbox.map(\.generation), [2])

        // A listing requested after that 404 settles it.
        guard case .completed = await store.reconcileJellyfinLibrary() else { return XCTFail("sync failed") }
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
    }

    // MARK: Backoff per Edit

    func testConcurrentSuccessOnBookBPreservesBackoffTimerAndRetriesBookA() async throws {
        let server = makeServer(["1": .init(), "2": .init()])
        let device = try await makeDevice(server, books: ["1", "2"].map { MockDevice.book($0, server: server) })
        let store = device.store
        // Long enough for the second edit to arrive in between.
        store.outboxBackoffDelays = [.seconds(2), .seconds(2)]
        device.signIn()
        server.setStatus(500, itemId: "1")
        store.toggleFavorite(bookId: "jf-1")
        try await waitUntil { store.outboxRetryState[key("1")] != nil }
        let timer = try XCTUnwrap(store.outboxBackoffTask)

        store.toggleFavorite(bookId: "jf-2")
        try await waitUntil { store.pendingRemoteMutations[key("2")] == nil }
        XCTAssertEqual(server.item("2")?.isFavorite, true)
        XCTAssertFalse(timer.isCancelled)
        XCTAssertEqual(store.outboxBackoffTask, timer)
        XCTAssertEqual(store.outboxRetryState[key("1")]?.attempt, 1)

        // Nobody asks for a flush: only the timer can deliver it.
        server.setStatus(nil, itemId: "1")
        try await waitUntil { store.pendingRemoteMutations.isEmpty }
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertEqual(server.writes.map(\.itemId), ["1", "2", "1"])
        XCTAssertNil(store.outboxBackoffTask)
        XCTAssertTrue(store.outboxRetryState.isEmpty)
    }

    func testExhaustedBackoffOnBookADoesNotStarveBookB() async throws {
        let server = makeServer(["1": .init(), "2": .init()])
        let device = try await makeDevice(server, books: ["1", "2"].map { MockDevice.book($0, server: server) })
        let store = device.store
        store.outboxBackoffDelays = [.milliseconds(20)]
        device.signIn()
        server.setStatus(500, itemId: "1")
        server.setStatus(500, itemId: "2")
        store.toggleFavorite(bookId: "jf-1")
        try await waitUntil { store.outboxRetryState[key("1")].map { $0.nextRetryAt == nil } == true }
        XCTAssertEqual(server.writes.count, 2, "sent once and retried once")
        XCTAssertNil(store.outboxBackoffTask)

        // Must not fire while this test looks at it.
        store.outboxBackoffDelays = [.seconds(600)]
        store.toggleFavorite(bookId: "jf-2")
        try await waitUntil { store.outboxRetryState[key("2")] != nil }
        XCTAssertNotNil(store.outboxBackoffTask)
        XCTAssertEqual(store.outboxRetryState[key("2")]?.attempt, 1)
        XCTAssertNil(store.outboxRetryState[key("1")]?.nextRetryAt)
    }

    /// The first failure stops the flush, so the second edit is due but never tried. That must not repeat at once forever.
    func testRetriesOfEditsBehindAPersistentFailureComeToAnEnd() async throws {
        let server = makeServer(["1": .init(), "2": .init()])
        let device = try await makeDevice(server, books: ["1", "2"].map { MockDevice.book($0, server: server) })
        let store = device.store
        store.outboxBackoffDelays = [.milliseconds(20), .milliseconds(20)]
        device.signIn()
        for id in ["1", "2"] {
            server.setStatus(500, itemId: id)
            store.toggleFavorite(bookId: "jf-\(id)")
        }
        try await waitUntil {
            store.outboxRetryState.count == 2 && store.outboxRetryState.values.allSatisfy { $0.nextRetryAt == nil }
        }
        XCTAssertNil(store.outboxBackoffTask)
        XCTAssertEqual(Set(store.pendingRemoteMutations.keys), [key("1"), key("2")])

        for id in ["1", "2"] {
            server.setStatus(nil, itemId: id)
        }
        let result = await store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 2, succeeded: 2))
        XCTAssertTrue(store.outboxRetryState.isEmpty)
    }

    func testSwitchingAccountsStopsTheRetriesOfThePreviousOne() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDeviceWithUnsentFavorites(server, ["1"])
        server.setStatus(500, itemId: "1")
        await device.store.flushPendingRemoteMutations()
        XCTAssertNotNil(device.store.outboxBackoffTask)

        device.signIn(userId: "user-2")
        XCTAssertNil(device.store.outboxBackoffTask)
        XCTAssertTrue(device.store.outboxRetryState.isEmpty)
        XCTAssertNotNil(device.store.pendingRemoteMutations[key("1")], "sent when its account is back")
    }
}
