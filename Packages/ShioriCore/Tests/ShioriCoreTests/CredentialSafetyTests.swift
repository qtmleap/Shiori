@testable import ShioriCore
import XCTest

/// A login the Keychain cannot read right now, and what the server learns when the user signs out.
@MainActor
final class CredentialSafetyTests: LibrarySandboxTestCase {
    // MARK: Unreadable Keychain

    func testReadResultTellsAMissingValueFromAnError() {
        func read(_ status: OSStatus) -> KeychainReadResult {
            KeychainStore.readResult { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        XCTAssertEqual(KeychainStore.readResult { "token" }, .found("token"))
        XCTAssertEqual(KeychainStore.readResult { nil }, .notFound)
        XCTAssertEqual(read(errSecItemNotFound), .notFound)
        XCTAssertEqual(read(errSecInteractionNotAllowed), .error(errSecInteractionNotAllowed))
        XCTAssertEqual(KeychainReadResult.found("token").value, "token")
        XCTAssertNil(KeychainReadResult.error(errSecInteractionNotAllowed).value)
    }

    func testStoresWithoutTypedReadsStillWork() {
        struct Plain: JellyfinCredentialStoring {
            func save(_: String, forKey _: String) -> Bool {
                true
            }

            func load(forKey key: String) -> String? {
                key == "known" ? "value" : nil
            }

            func delete(forKey _: String) -> Bool {
                true
            }

            func erase(forKey _: String) throws {}
        }
        XCTAssertEqual(Plain().read(forKey: "known"), .found("value"))
        XCTAssertEqual(Plain().read(forKey: "other"), .notFound)
    }

    func testLoginThatCouldNotBeReadComesBackOnceItCan() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1", user: "alice")]))
        let first = await sandbox.launchAndLoad()
        signIn(first, "alice")

        sandbox.credentials.setReadsFail(true)
        let locked = await sandbox.launchAndLoad()
        let client = locked.jellyfinClient
        XCTAssertFalse(client.isConnected)
        XCTAssertEqual(client.credentialReadError, errSecInteractionNotAllowed)
        XCTAssertFalse(client.retryRestoringSession(), "still locked")
        XCTAssertEqual(client.credentialReadError, errSecInteractionNotAllowed)
        let epoch = client.sessionEpoch

        sandbox.credentials.setReadsFail(false)
        sandbox.credentials.onRead = { XCTAssertFalse(Thread.isMainThread, "read off the main thread") }
        locked.handleAppDidBecomeActive()
        await locked.sessionRestoreTask?.value
        sandbox.credentials.onRead = nil

        XCTAssertEqual(client.session?.userId, "alice")
        XCTAssertEqual(client.accessToken, "token-alice")
        XCTAssertNil(client.credentialReadError)
        XCTAssertGreaterThan(client.sessionEpoch, epoch)
        XCTAssertEqual(locked.books.map(\.id), ["jf-1"], "the library follows")
    }

    func testLoginReadTooLateDoesNotReplaceANewerOne() async throws {
        let sandbox = try makeSandbox()
        let first = await sandbox.launchAndLoad()
        signIn(first, "alice")
        sandbox.credentials.setReadsFail(true)
        let store = await sandbox.launchAndLoad()
        sandbox.credentials.setReadsFail(false)

        let read = expectation(description: "token read")
        let resume = DispatchSemaphore(value: 0)
        sandbox.credentials.onRead = {
            read.fulfill()
            resume.wait()
        }
        store.handleAppDidBecomeActive()
        await fulfillment(of: [read], timeout: 60)
        sandbox.credentials.onRead = nil
        signIn(store, "bob")
        resume.signal()
        await store.sessionRestoreTask?.value

        XCTAssertEqual(store.jellyfinClient.session?.userId, "bob")
        XCTAssertEqual(store.jellyfinClient.accessToken, "token-bob")
    }

    func testMissingTokenAndSigningOutLeaveNothingToRestore() async throws {
        let sandbox = try makeSandbox()
        let first = await sandbox.launchAndLoad()
        XCTAssertNil(first.jellyfinClient.credentialReadError, "never signed in")
        signIn(first, "alice")

        sandbox.credentials.setReadsFail(true)
        let client = await sandbox.launchAndLoad().jellyfinClient
        client.signOut()
        XCTAssertNil(client.credentialReadError)
        sandbox.credentials.setReadsFail(false)
        XCTAssertFalse(client.retryRestoringSession())
        let next = await sandbox.launchAndLoad().jellyfinClient
        XCTAssertFalse(next.isConnected)
        XCTAssertNil(next.credentialReadError)
    }

    // MARK: Authorization header

    func testTokenIsFoundInTheAuthorizationHeader() {
        func token(_ header: String?) -> String? {
            JellyfinClient.accessToken(inAuthorizationHeader: header)
        }
        for value in ["abc", "a b", "a=b, c", "a\"b"] {
            let header = JellyfinClient.authorizationHeader(deviceId: "d", deviceName: "My, Token=phone", token: value)
            XCTAssertEqual(token(header), value)
        }
        XCTAssertNil(token(JellyfinClient.authorizationHeader(deviceId: "d", token: nil)))
        for header in [nil, "", "Bearer abc", "MediaBrowser Client=\"x\", Token=\"\""] {
            XCTAssertNil(token(header))
        }
    }
}

@MainActor
final class LogoutRequestTests: TransportProbeTestCase {
    func testSigningOutRevokesTheTokenInTheBackground() async throws {
        let probe = makeProbe()
        let client = makeClient()
        try signIn(client, to: probe.url)
        let header = client.authHeader(token: "token-user-1")
        probe.answer(.status(204))

        client.signOut()

        XCTAssertFalse(client.isConnected, "at once")
        XCTAssertEqual(probe.requests.count, 0)
        try await waitUntil { probe.requests.count == 1 }
        let request = try XCTUnwrap(probe.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url, probe.url + "/Sessions/Logout")
        XCTAssertEqual(request.header("Authorization"), header)
        XCTAssertTrue(client.sessionCache.isEmpty)
        client.signOut()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.requests.count, 1, "nobody was signed in any more")
    }

    func testFailedRevocationDoesNotAffectTheNextLogin() async throws {
        let probe = makeProbe()
        let client = makeClient()
        for answer in [TransportProbe.Answer.status(401), .status(500), .failure(.notConnectedToInternet)] {
            let count = probe.requests.count
            probe.answer(answer)
            try signIn(client, to: probe.url)
            client.signOut()
            try signIn(client, to: probe.url, userId: "user-2")
            try await waitUntil { probe.requests.count == count + 1 }
            XCTAssertEqual(client.accessToken, "token-user-2")
            XCTAssertFalse(client.isAuthenticationExpired)
            // A refused login has no token left to revoke.
            client.markAuthenticationExpired()
            client.signOut()
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.requests.count, 3)
    }

    func testRevocationNeverLeavesTheServer() async throws {
        let (probe, other) = (makeProbe(), makeProbe())
        let client = makeClient()
        try signIn(client, to: probe.url)
        probe.answer(.redirect(other.url))
        client.signOut()
        try await waitUntil { probe.stopped == 1 }
        XCTAssertEqual(probe.requests.count, 1)
        XCTAssertEqual(other.requests.count, 0)
    }

    func testEditsUnderWayAreFinishedFirst() async throws {
        let probe = makeProbe()
        let client = makeClient()
        let auth = try signIn(client, to: probe.url)
        probe.hold()
        let edit = Task {
            try await client.enqueueBookMutation(tailKey: "k") {
                try await client.pushFavorite(itemId: "i", isFavorite: true, auth: auth)
            }
        }
        try await waitUntil { probe.requests.count == 1 }
        client.signOut()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.requests.count, 1)
        probe.release()
        _ = await edit.result
        try await waitUntil { probe.requests.count == 2 }
        XCTAssertEqual(probe.requests.last?.url, probe.url + "/Sessions/Logout")
    }
}
