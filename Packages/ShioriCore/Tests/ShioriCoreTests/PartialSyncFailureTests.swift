@testable import ShioriCore
import XCTest

/// The server lists the library but does not take every local edit: that is never a successful sync.
@MainActor
final class PartialSyncFailureTests: MockDeviceTestCase {
    private func makeDevice(_ server: MockJellyfinServer, _ ids: [String]) async throws -> MockDevice {
        try await makeDevice(server, books: ids.map { MockDevice.book($0, server: server) })
    }

    private func assertPartial(
        _ outcome: JellyfinSyncOutcome, _ count: Int, _ device: MockDevice, _ context: String = "", line: UInt = #line,
    ) {
        guard case let .partialSyncFailure(failed, message) = outcome else {
            return XCTFail("\(context) \(outcome)", line: line)
        }
        XCTAssertEqual(failed, count, context, line: line)
        XCTAssertFalse(message.isEmpty, context, line: line)
        XCTAssertEqual(device.store.lastJellyfinSyncOutcome, outcome, context, line: line)
        XCTAssertEqual(device.store.lastSyncMessage?.contains(message), true, "no success message", line: line)
    }

    func testForbiddenEditWithSuccessfulListingIsAPartialFailure() async throws {
        let server = makeServer(["1": .init(), "2": .init(), "new": .init()])
        let device = try await makeDevice(server, ["1", "2"])
        for id in ["1", "2"] {
            device.store.toggleFavorite(bookId: "jf-\(id)")
        }
        server.setStatus(403, itemId: "1")
        device.signIn()

        // Also when it is repeated: the refused edit stays unsent.
        for _ in 0 ..< 2 {
            await assertPartial(device.store.syncJellyfinLibrary(), 1, device)
            XCTAssertFalse(device.client.isAuthenticationExpired, "only the item is off limits")
            XCTAssertFalse(device.store.lastSyncFailed, "the library itself is up to date")
        }
        XCTAssertEqual(server.item("2")?.isFavorite, true, "other edits are not blocked")
        XCTAssertNotNil(device.store.book(id: MockDevice.syncedBookId("new")), "the listing was applied")
        XCTAssertEqual(device.store.book(id: "jf-1")?.isFavorite, true, "the edit is not undone")
        XCTAssertNil(device.store.outboxBackoffTask)

        server.setStatus(nil, itemId: "1")
        guard case .completed = await device.store.syncJellyfinLibrary() else { return XCTFail("permission granted") }
        XCTAssertEqual(server.item("1")?.isFavorite, true)
    }

    /// Signed in, an edit is sent right away, so the sync only meets what is left of an earlier refusal.
    func testEditRefusedBeforeTheSyncStillCounts() async throws {
        for status in [400, 403] {
            let server = makeServer(["1": .init()])
            let device = try await makeDevice(server, ["1"])
            device.signIn()
            server.setStatus(status, itemId: "1")
            device.store.toggleFavorite(bookId: "jf-1")
            await device.store.flushPendingRemoteMutations()
            XCTAssertEqual(server.writes.isEmpty, false)

            await assertPartial(device.store.syncJellyfinLibrary(), 1, device, "\(status)")
        }
    }

    func testEditsBehindTheFailureThatStoppedTheFlushCount() async throws {
        for status in [401, 500] {
            let server = makeServer(["1": .init(), "2": .init(), "3": .init()])
            let device = try await makeDevice(server, ["1", "2", "3"])
            for id in ["1", "2", "3"] {
                device.store.toggleFavorite(bookId: "jf-\(id)")
            }
            server.setStatus(status, itemId: "1")
            device.signIn()

            await assertPartial(device.store.syncJellyfinLibrary(), 3, device, "\(status)")
            XCTAssertEqual(server.writes.count, 1, "\(status)")
        }
    }

    func testUnresolvedConflictCounts() async throws {
        let newer = JellyfinDateCoding.format(Date().addingTimeInterval(3600))
        let server = makeServer(["1": .init(rawUserData: .init(played: false, lastPlayedDate: newer))])
        let device = try await makeDevice(server, ["1"])
        device.store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
        device.signIn()
        await assertPartial(device.store.syncJellyfinLibrary(), 1, device)
    }

    func testFailedListingOutweighsAFailedEdit() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, ["1"])
        device.store.toggleFavorite(bookId: "jf-1")
        server.setStatus(403, itemId: "1")
        server.setListingStatus(500)
        device.signIn()
        guard case .failed = await device.store.syncJellyfinLibrary() else { return XCTFail("nothing was listed") }
        XCTAssertTrue(device.store.lastSyncFailed)
    }

    func testEditThatArrivedDuringTheListingDoesNotCount() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, ["1"])
        device.store.toggleFavorite(bookId: "jf-1")
        server.setStatus(403, itemId: "1")
        server.hold("Items")
        device.signIn()
        let sync = Task { await device.store.syncJellyfinLibrary() }
        try await waitUntil { server.calls.contains { $0.endpoint == "Items" } }
        server.setStatus(nil, itemId: "1")
        await device.store.flushPendingRemoteMutations()
        server.release()
        guard case .completed = await sync.value else { return XCTFail("everything was sent") }
    }
}

/// Downloads bypass `JellyfinClient`'s own requests, but their refusal says the same about the login.
@MainActor
final class DownloadAuthenticationTests: XCTestCase {
    private var harness: DownloadHarness!

    override func setUp() async throws {
        harness = try DownloadHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testOnlyA401OfTheCurrentLoginMarksIt() async throws {
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
        let client = harness.client
        for status in [403, 500, 401] {
            let failed = expectation(description: "\(status)")
            store.onDownloadEvent = { _ in
                XCTAssertEqual(client.isAuthenticationExpired, status == 401, "known when the failure is told: \(status)")
                failed.fulfill()
            }
            harness.stub(status: status, body: Data())
            store.downloadBook(harness.item)
            await fulfillment(of: [failed], timeout: 60)
        }

        // The answer to a request of the previous login.
        try client.saveSession(XCTUnwrap(client.session), token: "renewed")
        client.noteAuthenticationRefusal(ofToken: "token")
        XCTAssertFalse(client.isAuthenticationExpired)
    }
}
