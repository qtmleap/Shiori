@testable import ShioriCore
import XCTest

@MainActor
final class RemoteOutboxReconciliationTests: MockDeviceTestCase {
    private func books(_ ids: [String], _ server: MockJellyfinServer) -> [MangaItem] {
        ids.map { MockDevice.book($0, server: server) }
    }

    func testOfflineFavoriteSurvivesRestartAndStaleSyncThenClearsAfterReconnectPush() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: books(["1"], server))
        device.store.toggleFavorite(bookId: "jf-1")
        await device.store.flushPendingWrites()
        XCTAssertEqual(device.persistedOutbox.map(\.favoriteValue), [true])

        device.restart()
        await device.store.waitUntilLoaded()
        XCTAssertEqual(device.store.book(id: "jf-1")?.isFavorite, true)

        // The server rejects the push for now, so the sync sees its stale "not favorite".
        server.setStatus(500, itemId: "1")
        device.signIn()
        guard case .partialSyncFailure(failedOutboundCount: 1, _) = await device.store.reconcileJellyfinLibrary() else {
            return XCTFail("the edit was not sent")
        }
        XCTAssertEqual(device.store.book(id: "jf-1")?.isFavorite, true)
        XCTAssertEqual(server.item("1")?.isFavorite, false)
        XCTAssertEqual(device.persistedOutbox.count, 1)

        server.setStatus(nil, itemId: "1")
        let result = await device.store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, succeeded: 1))
        await device.store.flushPendingWrites()
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
        XCTAssertNil(device.store.outboxBackoffTask)
    }

    func testAckedEditDuringInFlightFetchIsNotOverwrittenByOlderSnapshot() async throws {
        let server = makeServer(["1": .init(), "2": .init(isFavorite: true)])
        let device = try await makeDevice(server, books: books(["1", "2"], server))
        let store = device.store
        device.signIn()
        server.hold("Items")
        let sync = Task { await store.reconcileJellyfinLibrary() }
        try await waitUntil { server.calls.contains { $0.endpoint == "Items" } }

        store.toggleFavorite(bookId: "jf-1")
        store.updateReadingProgress(bookId: "jf-1", currentPage: 40, totalPages: 100)
        store.markAsUnread(bookId: "jf-1")
        store.updateReadingProgress(bookId: "jf-1", currentPage: 7, totalPages: 100)
        await store.flushPendingWrites()
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty, "confirmed before the listing arrives")

        server.release()
        guard case .completed = await sync.value else { return XCTFail("sync failed") }
        XCTAssertEqual(store.book(id: "jf-1")?.isFavorite, true)
        XCTAssertEqual(store.book(id: "jf-1")?.currentPage, 7)
        XCTAssertEqual(store.book(id: "jf-2")?.isFavorite, true, "untouched rows still follow the server")

        // The fence only covers listings requested before the edit.
        server.update("1") { $0.isFavorite = false }
        _ = await store.reconcileJellyfinLibrary()
        XCTAssertEqual(store.book(id: "jf-1")?.isFavorite, false)
    }

    func testReconnectFlushDoesNotClobberNewerRemoteProgress() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: books(["1"], server))
        device.store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
        let tuesday = Date().addingTimeInterval(86400)
        server.update("1") { ($0.played, $0.lastPlayedDate) = (true, JellyfinDateCoding.format(tuesday)) }

        device.signIn()
        let result = await device.store.flushPendingRemoteMutations(checkServerRecency: true)
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, resolvedFromServer: 1))
        XCTAssertTrue(server.writes.isEmpty)
        let book = try XCTUnwrap(device.store.book(id: "jf-1"))
        XCTAssertTrue(book.isCompleted)
        XCTAssertEqual(try XCTUnwrap(book.lastReadDate).timeIntervalSince(tuesday), 0, accuracy: 0.01)
        XCTAssertTrue(device.store.readingState(for: "jf-1").isCompleted)
        XCTAssertTrue(device.store.continueReadingBooks.isEmpty)

        await device.store.flushPendingWrites()
        XCTAssertEqual(device.persistedBook("jf-1")?.isCompleted, true)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
    }

    func testHTTPNeverPrecedesDurablePersistence() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: books(["1"], server))
        device.signIn()
        let actor = try await XCTUnwrap(device.store.writer).persistenceActor()
        await actor.injectFaults(.save, count: .max)

        device.store.toggleFavorite(bookId: "jf-1")
        await device.store.flushPendingWrites()
        let result = await device.store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, failed: 1))
        XCTAssertTrue(server.calls.isEmpty)
        XCTAssertEqual(device.store.pendingRemoteMutations.count, 1)

        await actor.injectFaults(.save, count: 0)
        await device.store.flushPendingWrites()
        XCTAssertEqual(server.writes.map(\.endpoint), ["FavoriteItems"])
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertEqual(device.persistedBook("jf-1")?.isFavorite, true)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
    }

    func testOfflineEditWhileSignedOutAndOnHiddenRowEntersOutbox() async throws {
        let server = makeServer(["1": .init(), "2": .init()])
        let device = try await makeDevice(server, books: books(["1", "2"], server))
        let store = device.store
        let scope = JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: server.url)
        let listing = JellyfinBaseItem(id: "1", name: "Book 1", type: "Book")
        guard case .completed = await store.applyJellyfinSnapshot([listing], scope: scope) else { return XCTFail("sync failed") }
        XCTAssertNotNil(store.hiddenRemoteBook(id: "jf-2"))

        store.toggleFavorite(bookId: "jf-1")
        store.updateReadingProgress(bookId: "jf-2", currentPage: 20, totalPages: 100)
        await store.flushPendingWrites()
        XCTAssertEqual(Set(device.persistedOutbox.map(\.key)), [
            PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: "jf-1", field: .favorite),
            PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: "jf-2", field: .progress),
        ])

        device.signIn(userId: "user-2")
        await store.flushPendingRemoteMutations()
        XCTAssertTrue(server.calls.isEmpty, "another account's edits stay put")

        device.signIn()
        let result = await store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, succeeded: 1))
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertEqual(store.pendingRemoteMutations.keys.map(\.bookId), ["jf-2"], "hidden rows wait for their revival")

        guard case let .completed(summary) = await store.reconcileJellyfinLibrary() else { return XCTFail("sync failed") }
        XCTAssertEqual(summary.restored, 1)
        XCTAssertEqual(store.book(id: "jf-2")?.currentPage, 20)
        try await waitUntil { server.item("2")?.ticks == 2_000_000 }
    }

    func testStartupHydrationMergesOutboxEvenWhenBooksEmptyAndMemoryWins() async throws {
        let server = makeServer(["1": .init()])
        let key = PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: "jf-1", field: .progress)
        let persisted = PendingRemoteMutation(
            key: key,
            jellyfinItemId: "1",
            generation: 5,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            progressAction: .updatePosition,
            currentPage: 3,
            totalPages: 100,
        )
        let device = try await makeDevice(server, outbox: [persisted])
        XCTAssertTrue(device.store.books.isEmpty)
        XCTAssertEqual(device.store.pendingRemoteMutations[key], persisted)
        XCTAssertTrue(device.store.requiresRecencyCheckKeys.contains(key))

        device.restart()
        XCTAssertFalse(device.store.hasHydratedOutbox)
        device.store.books = books(["1"], server)
        device.store.updateReadingProgress(bookId: "jf-1", currentPage: 50, totalPages: 100)
        await device.store.waitUntilLoaded()
        await device.store.flushPendingWrites()
        XCTAssertEqual(device.store.pendingRemoteMutations[key]?.generation, 6)
        XCTAssertEqual(device.persistedOutbox.map(\.generation), [6])
        XCTAssertEqual(device.persistedOutbox.map(\.currentPage), [50])
    }

    func testFlushStopsOn401And5xxAndDrops404() async throws {
        for status in [401, 500] {
            let server = makeServer(["1": .init(), "2": .init(), "3": .init()])
            let device = try await makeDevice(server, books: books(["1", "2", "3"], server))
            for id in ["1", "2", "3"] { device.store.toggleFavorite(bookId: "jf-\(id)") }
            server.setStatus(404, itemId: "1")
            server.setStatus(status, itemId: "2")
            device.signIn()

            let result = await device.store.flushPendingRemoteMutations()
            XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 2, failed: 1, dropped: 1), "HTTP \(status)")
            XCTAssertEqual(server.calls.compactMap(\.itemId), ["1", "2"], "HTTP \(status)")
            XCTAssertEqual(Set(device.store.pendingRemoteMutations.keys.map(\.bookId)), ["jf-2", "jf-3"])
            XCTAssertEqual(device.store.outboxBackoffTask != nil, status == 500, "only transient failures are retried")
        }
    }

    func testWipingABookDiscardsItsUnsentEdits() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: books(["1"], server))
        device.store.toggleFavorite(bookId: "jf-1")
        await device.store.flushPendingWrites()
        try device.store.removeBooks([XCTUnwrap(device.store.book(id: "jf-1"))])
        await device.store.flushPendingWrites()
        XCTAssertTrue(device.store.pendingRemoteMutations.isEmpty)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
    }

    func testPermanentRejectionDoesNotBlockOtherEditsAndIsNotRetriedUntilEditedAgain() async throws {
        let server = makeServer(["1": .init(), "2": .init(), "3": .init()])
        let device = try await makeDevice(server, books: books(["1", "2", "3"], server))
        let store = device.store
        for id in ["1", "2", "3"] { store.toggleFavorite(bookId: "jf-\(id)") }
        server.setStatus(400, itemId: "1")
        device.signIn()

        let result = await store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 3, succeeded: 2, failed: 1))
        XCTAssertEqual(server.item("2")?.isFavorite, true)
        XCTAssertEqual(server.item("3")?.isFavorite, true)
        XCTAssertNil(store.outboxBackoffTask)
        let rejected = try XCTUnwrap(store.rejectedMutations.first)
        XCTAssertEqual(rejected.key.bookId, "jf-1")
        XCTAssertFalse(rejected.value.message.isEmpty)
        await store.flushPendingWrites()
        XCTAssertEqual(device.persistedOutbox.map(\.key.bookId), ["jf-1"], "the refused edit is kept, the others are done")

        let callCount = server.calls.count
        let second = await store.flushPendingRemoteMutations()
        XCTAssertEqual(second, RemoteOutboxFlushResult())
        XCTAssertEqual(server.calls.count, callCount)

        // Off and on again: a new edit gets its own chance.
        server.setStatus(nil, itemId: "1")
        store.toggleFavorite(bookId: "jf-1")
        store.toggleFavorite(bookId: "jf-1")
        await store.flushPendingWrites()
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
        XCTAssertTrue(store.rejectedMutations.isEmpty)
    }

    func testNewerRemoteDateWithoutUsableProgressKeepsUnsentEditAndServerState() async throws {
        let newer = JellyfinDateCoding.format(Date().addingTimeInterval(3600))
        let unusable: [String: JellyfinUserData] = [
            "zero ticks": .init(playbackPositionTicks: 0, played: false, lastPlayedDate: newer),
            "missing ticks": .init(played: false, lastPlayedDate: newer),
            "invalid percentage": .init(played: false, lastPlayedDate: newer, playedPercentage: 45000),
            "implausible ticks": .init(playbackPositionTicks: 20_000_000_000, played: false, lastPlayedDate: newer),
        ]
        for (name, userData) in unusable {
            let server = makeServer(["1": .init(rawUserData: userData), "2": .init()])
            let device = try await makeDevice(server, books: books(["1", "2"], server))
            let store = device.store
            store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
            store.updateReadingProgress(bookId: "jf-2", currentPage: 20, totalPages: 100)
            device.signIn()

            let result = await store.flushPendingRemoteMutations(checkServerRecency: true)
            XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 2, succeeded: 1, failed: 1), name)
            // Not even a flush that trusts local edits may overwrite the server now.
            await store.flushPendingWrites()
            XCTAssertEqual(server.writes.map(\.itemId), ["2"], name)
            XCTAssertEqual(store.book(id: "jf-1")?.currentPage, 10, name)
            XCTAssertEqual(device.persistedOutbox.map(\.key.bookId), ["jf-1"], name)
            XCTAssertNil(store.outboxBackoffTask, name)

            // Resolved as soon as the server reports something usable.
            server.update("1") { $0 = .init(ticks: 5_000_000, lastPlayedDate: newer) }
            await store.flushPendingRemoteMutations()
            XCTAssertEqual(store.book(id: "jf-1")?.currentPage, 50, name)
            XCTAssertTrue(store.pendingRemoteMutations.isEmpty, name)
        }
    }

    func testJoiningAWeakerFlushUpgradesItsRecencyCheck() async throws {
        let server = makeServer(["1": .init(), "2": .init()])
        let device = try await makeDevice(server, books: books(["1", "2"], server))
        let store = device.store
        store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
        store.updateReadingProgress(bookId: "jf-2", currentPage: 20, totalPages: 100)
        device.signIn()
        server.hold("UserData")

        let weak = Task { await store.flushPendingRemoteMutations(checkServerRecency: false) }
        try await waitUntil { server.progressPosts.count == 1 }
        let strict = Task { await store.flushPendingRemoteMutations(checkServerRecency: true) }
        try await waitUntil { store.activeOutboxFlush?.recency.checkServerRecency == true }
        server.release()

        let results = await [weak.value, strict.value]
        XCTAssertEqual(results, Array(repeating: RemoteOutboxFlushResult(attempted: 2, succeeded: 2), count: 2))
        XCTAssertEqual(server.calls.map { "\($0.method) \($0.itemId ?? "")" }, ["POST 1", "GET 2", "POST 2"])
    }
}

// MARK: - Merging With the Persisted Library and Server Listings

extension RemoteOutboxReconciliationTests {
    func testStartupHydrationKeepsOnlyLocallyEditedFieldsOfPersistedBook() async throws {
        let server = makeServer(["1": .init(), "2": .init()])
        var persisted = books(["1", "2"], server)
        for index in persisted.indices {
            persisted[index].currentPage = 5
            persisted[index].overview = "from disk"
        }
        persisted[0].isFavorite = true
        // Its edit is already part of the persisted row, so the in-memory row must not win.
        let diskEdit = PendingRemoteMutation(
            key: PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: "jf-2", field: .progress),
            jellyfinItemId: "2",
            generation: 1,
            updatedAt: Date(),
            progressAction: .updatePosition,
            currentPage: 5,
            totalPages: 100,
        )
        let device = try await makeDevice(server, books: persisted, outbox: [diskEdit])
        device.restart()
        let store = device.store
        store.books = books(["1", "2"], server)
        store.updateReadingProgress(bookId: "jf-1", ReadingProgressUpdate(
            currentPage: 50,
            totalPages: 100,
            chapterProgress: 0.25,
        ))
        store.toggleFavorite(bookId: "jf-2")
        XCTAssertFalse(store.isLoaded)
        await store.waitUntilLoaded()
        await store.flushPendingWrites()

        for book in try [
            XCTUnwrap(store.book(id: "jf-1")),
            XCTUnwrap(device.persistedBook("jf-1")),
        ] {
            XCTAssertEqual(book.currentPage, 50)
            XCTAssertEqual(book.chapterProgress, 0.25)
            XCTAssertNotNil(book.lastReadDate)
            XCTAssertTrue(book.isFavorite)
            XCTAssertEqual(book.overview, "from disk")
        }
        XCTAssertEqual(store.readingState(for: "jf-1").currentPage, 50)
        XCTAssertEqual(store.continueReadingBooks.map(\.id).first, "jf-1")
        XCTAssertEqual(store.book(id: "jf-2")?.isFavorite, true)
        XCTAssertEqual(store.book(id: "jf-2")?.currentPage, 5)
        XCTAssertEqual(device.persistedBook("jf-2")?.currentPage, 5)
    }

    func testCallerSuppliedFenceProtectsEditsConfirmedDuringTheFetch() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: books(["1"], server))
        let store = device.store
        device.signIn()
        let scope = JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: server.url)
        let fence = store.captureReconciliationFence(for: scope)
        let stale = try await device.client.fetchAllBooks()
        store.toggleFavorite(bookId: "jf-1")
        await store.flushPendingWrites()
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)

        let other = JellyfinLibraryScope(serverId: "srv-1", userId: "user-2", serverURL: server.url)
        let mismatched = await store.applyJellyfinSnapshot(stale, scope: other, fence: fence)
        XCTAssertEqual(mismatched, .sessionChanged)
        guard case .completed = await store.applyJellyfinSnapshot(stale, scope: scope, fence: fence) else {
            return XCTFail("sync failed")
        }
        XCTAssertEqual(store.book(id: "jf-1")?.isFavorite, true)
    }
}
