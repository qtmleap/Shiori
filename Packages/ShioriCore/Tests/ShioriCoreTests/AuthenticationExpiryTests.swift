@testable import ShioriCore
import XCTest

/// `JellyfinClient.isAuthenticationExpired`: set by whoever notices, cleared by the next login or accepted request.
@MainActor
final class AuthenticationExpiryTests: MockDeviceTestCase {
    private func makeSignedInDevice(_ server: MockJellyfinServer) async throws -> MockDevice {
        let device = try await makeDevice(server, books: [MockDevice.book("1", server: server)])
        device.signIn()
        return device
    }

    func testRefusedLibraryFetchMarksTheLoginAndAnAcceptedOneClearsIt() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeSignedInDevice(server)
        server.setListingStatus(401)
        let refused = await device.store.syncJellyfinLibrary()
        guard case .failed = refused else { return XCTFail("\(refused)") }
        XCTAssertEqual(device.store.lastJellyfinSyncOutcome, refused)
        XCTAssertTrue(device.client.isAuthenticationExpired)
        XCTAssertTrue(device.client.isConnected, "the user decides when to sign in again")
        XCTAssertNotNil(device.store.book(id: "jf-1"), "the library is untouched")

        server.setListingStatus(nil)
        guard case .completed = await device.store.syncJellyfinLibrary() else { return XCTFail("sync failed") }
        XCTAssertFalse(device.client.isAuthenticationExpired)
    }

    func testOtherFailuresSayNothingAboutTheLogin() async throws {
        let server = makeServer([:])
        let device = try await makeSignedInDevice(server)
        for status in [403, 404, 500, 503] {
            server.setListingStatus(status)
            guard case .failed = await device.store.syncJellyfinLibrary() else { return XCTFail("\(status)") }
            XCTAssertFalse(device.client.isAuthenticationExpired, "\(status)")
        }
        server.stop()
        guard case .failed = await device.store.syncJellyfinLibrary() else { return XCTFail("offline") }
        XCTAssertFalse(device.client.isAuthenticationExpired, "offline")
    }

    /// Either way the edit is kept, but HTTP 403 only concerns the one item.
    func testRefusedOutboxFlushKeepsTheEditAndMarksTheLoginOnlyOn401() async throws {
        for status in [401, 403] {
            let server = makeServer(["1": .init()])
            let device = try await makeSignedInDevice(server)
            server.setStatus(status, itemId: "1")
            device.store.toggleFavorite(bookId: "jf-1")

            await device.store.flushPendingRemoteMutations(checkServerRecency: false)

            XCTAssertEqual(device.client.isAuthenticationExpired, status == 401, "\(status)")
            XCTAssertEqual(device.store.pendingRemoteMutations.count, 1)
            server.setStatus(nil, itemId: "1")
            await device.store.flushPendingRemoteMutations()
            XCTAssertTrue(device.store.pendingRemoteMutations.isEmpty)
            XCTAssertFalse(device.client.isAuthenticationExpired, "the login works after all")
        }
    }

    func testRefusedProgressCheckMarksTheLogin() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeSignedInDevice(server)
        server.setStatus(401, itemId: "1")
        device.store.updateReadingProgress(bookId: "jf-1", currentPage: 3, totalPages: 100)
        await device.store.flushPendingRemoteMutations(checkServerRecency: true)
        XCTAssertTrue(device.client.isAuthenticationExpired)
    }

    func testSigningInOrOutClearsTheMark() async throws {
        let device = try await makeSignedInDevice(makeServer([:]))
        device.client.markAuthenticationExpired()
        XCTAssertTrue(device.client.isAuthenticationExpired)
        var seenByObservers: [Bool] = []
        device.client.addSessionChangeObserver { [client = device.client] in
            seenByObservers.append(client.isAuthenticationExpired)
        }
        device.signIn()
        XCTAssertFalse(device.client.isAuthenticationExpired, "same account, new login")
        device.client.markAuthenticationExpired()
        device.client.signOut()
        XCTAssertFalse(device.client.isAuthenticationExpired)
        XCTAssertEqual(seenByObservers, [false, false])
        device.client.markAuthenticationExpired()
        XCTAssertFalse(device.client.isAuthenticationExpired, "there is no login that could expire")
    }

    /// The old account's refusal arrives after somebody else signed in.
    func testLateRefusalDoesNotMarkTheNextLogin() async throws {
        let server = makeServer([:])
        let device = try await makeSignedInDevice(server)
        server.setListingStatus(401)
        server.hold("Items")
        let client = device.client
        let fetch = Task { try await client.fetchAllBooks() }
        try await waitUntil { !server.calls.isEmpty }
        device.signIn(userId: "user-2")
        server.release()
        _ = await fetch.result
        XCTAssertFalse(client.isAuthenticationExpired)
    }
}
