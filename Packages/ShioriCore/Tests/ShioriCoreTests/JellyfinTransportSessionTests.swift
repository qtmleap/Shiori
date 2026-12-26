@testable import ShioriCore
import XCTest

/// What the transport does to the login: expiry, account switches and cancellation.
@MainActor
final class JellyfinTransportSessionTests: TransportProbeTestCase {
    private static let noItems = Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)

    // MARK: - Expired Logins

    func testOnlyAnEmpty401ExpiresTheLogin() async throws {
        let probe = makeProbe()
        let client = makeClient()
        for (status, expires) in [(401, true), (403, false), (404, false), (500, false)] {
            probe.answer(.status(status))
            let expected = JellyfinError.httpError(statusCode: status, message: nil)

            var auth = try signIn(client, to: probe.url)
            await assertThrows(expected) { try await client.fetchUserViews() }
            XCTAssertEqual(client.isAuthenticationExpired, expires, "views \(status)")

            auth = try signIn(client, to: probe.url)
            XCTAssertFalse(client.isAuthenticationExpired)
            await assertThrows(expected) { try await client.fetchUserData(itemId: "i", auth: auth) }
            XCTAssertEqual(client.isAuthenticationExpired, expires, "user data \(status)")

            auth = try signIn(client, to: probe.url)
            await assertThrows(expected) { try await client.pushFavorite(itemId: "i", isFavorite: true, auth: auth) }
            XCTAssertEqual(client.isAuthenticationExpired, expires, "favorite \(status)")
        }
    }

    func testLate401OfAnEarlierLoginSaysNothingAboutTheNewOne() async throws {
        let probe = makeProbe()
        let client = makeClient()
        try signIn(client, to: probe.url)
        probe.answer(.status(401))
        probe.hold()
        let fetch = Task { try await client.fetchUserViews() }
        try await waitUntil { probe.requests.count == 1 }
        try signIn(client, to: probe.url, userId: "user-2")
        probe.release()
        await assertThrows(JellyfinError.httpError(statusCode: 401, message: nil)) { try await fetch.value }
        XCTAssertFalse(client.isAuthenticationExpired)
        XCTAssertEqual(probe.requests.first?.header("X-Emby-Token"), "token-user-1")
    }

    /// The `Session` leaves the cache with the login, which must not abort what is still under way.
    func testRequestsUnderWaySurviveSigningInAndOut() async throws {
        let probe = makeProbe()
        let client = makeClient()
        probe.answer(.status(200, Self.noItems))
        let switches: [() throws -> Void] = [
            { try self.signIn(client, to: probe.url, userId: "user-2") },
            { client.signOut() },
        ]
        for switchLogin in switches {
            try signIn(client, to: probe.url)
            let count = probe.requests.count
            probe.hold()
            let fetch = Task { try await client.fetchUserViews() }
            try await waitUntil { probe.requests.count == count + 1 }
            try switchLogin()
            XCTAssertTrue(client.sessionCache.isEmpty)
            probe.release()
            let items = try await fetch.value
            XCTAssertTrue(items.isEmpty)
        }
    }

    // MARK: - Cancellation

    func testCancelledTaskSendsNothing() async throws {
        let probe = makeProbe()
        let client = makeClient()
        try signIn(client, to: probe.url)
        let fetch = Task { try await client.fetchUserViews() }
        // The task shares this actor, so it has not started yet.
        fetch.cancel()
        await assertThrows(CancellationError()) { try await fetch.value }
        XCTAssertEqual(probe.requests.count, 0)
    }

    func testCancellingStopsTheRequestAndKeepsTheLogin() async throws {
        let probe = makeProbe()
        let client = makeClient()
        try signIn(client, to: probe.url)
        probe.answer(.status(401))
        probe.hold()
        let fetch = Task { try await client.fetchUserViews() }
        try await waitUntil { probe.requests.count == 1 }
        XCTAssertEqual(probe.stopped, 0)
        fetch.cancel()
        await assertThrows(CancellationError()) { try await fetch.value }
        try await waitUntil { probe.stopped == 1 }
        XCTAssertFalse(client.isAuthenticationExpired)
        XCTAssertTrue(client.isConnected)
    }
}
