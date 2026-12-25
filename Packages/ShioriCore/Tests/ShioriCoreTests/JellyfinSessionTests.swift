import os
@testable import ShioriCore
import XCTest

@MainActor
final class JellyfinSessionTests: XCTestCase {
    private var defaults = UserDefaults()
    private var credentials = FakeCredentialStore()

    override func setUp() async throws {
        let suite = "jellyfin-session-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        credentials = FakeCredentialStore()
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    }

    /// A fresh client over the same storage, i.e. a relaunch.
    private func launch() -> JellyfinClient {
        JellyfinClient(defaults: defaults, credentialStore: credentials)
    }

    private func session(_ account: String) -> JellyfinServerSession {
        JellyfinServerSession(
            serverURL: "http://\(account).test",
            serverName: "Server \(account)",
            serverId: "srv-\(account)",
            userId: "user-\(account)",
            username: account,
            deviceId: "device",
        )
    }

    private func assertSignedOut(_ client: JellyfinClient, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(client.session, file: file, line: line)
        XCTAssertNil(client.accessToken, file: file, line: line)
        XCTAssertFalse(client.isConnected, file: file, line: line)
    }

    func testSavedSessionIsRestoredByNextLaunch() {
        let first = launch()
        assertSignedOut(first)
        first.saveSession(session("A"), token: "token-A")

        let second = launch()
        XCTAssertEqual(second.session, session("A"))
        XCTAssertEqual(second.accessToken, "token-A")
        XCTAssertTrue(second.isConnected)
        XCTAssertEqual(second.deviceId, first.deviceId)
    }

    func testAccountSwitchReplacesMetadataAndToken() {
        let client = launch()
        client.saveSession(session("A"), token: "token-A")
        client.saveSession(session("B"), token: "token-B")

        for current in [client, launch()] {
            XCTAssertEqual(current.session, session("B"))
            XCTAssertEqual(current.accessToken, "token-B")
        }
    }

    /// Relaunches right before and right after every token write, as if the app had been killed there.
    func testInterruptedAccountSwitchNeverMixesAccounts() {
        let client = launch()
        client.saveSession(session("A"), token: "token-A")

        var restored: [String] = []
        credentials.onAccess = { [unowned self] in
            let relaunched = launch()
            restored.append("\(relaunched.session?.username ?? "-")/\(relaunched.accessToken ?? "-")")
        }
        client.saveSession(session("B"), token: "token-B")
        credentials.onAccess = nil

        XCTAssertEqual(restored.count, 2)
        for state in restored {
            XCTAssertTrue(["-/-", "A/token-A", "B/token-B"].contains(state), "mixed accounts: \(state)")
        }
    }

    func testFailedTokenWriteNeverPairsNewAccountWithOldToken() {
        for deletesFail in [false, true] {
            credentials.setFailures(saves: false, deletes: false)
            let client = launch()
            client.saveSession(session("A"), token: "token-A")

            credentials.setFailures(saves: true, deletes: deletesFail)
            client.saveSession(session("B"), token: "token-B")

            assertSignedOut(launch())
            XCTAssertNil(defaults.data(forKey: JellyfinClient.sessionStorageKey))
            if !deletesFail { XCTAssertTrue(credentials.values.isEmpty) }

            // Storage recovers: the next login persists normally.
            credentials.setFailures(saves: false, deletes: false)
            client.saveSession(session("B"), token: "token-B")
            XCTAssertEqual(launch().session, session("B"))
            XCTAssertEqual(launch().accessToken, "token-B")
        }
    }

    func testSignOutClearsMetadataAndCredentials() {
        let client = launch()
        client.saveSession(session("A"), token: "token-A")
        client.signOut()

        assertSignedOut(client)
        XCTAssertNil(defaults.data(forKey: JellyfinClient.sessionStorageKey))
        XCTAssertTrue(credentials.values.isEmpty)
        assertSignedOut(launch())
    }

    func testNonPersistingClientLeavesStorageUntouched() {
        launch().saveSession(session("A"), token: "token-A")

        let ephemeral = JellyfinClient(
            restorePersistedSession: false,
            defaults: defaults,
            credentialStore: credentials,
        )
        assertSignedOut(ephemeral)
        ephemeral.saveSession(session("B"), token: "token-B")
        ephemeral.signOut()

        XCTAssertEqual(launch().session, session("A"))
        XCTAssertEqual(launch().accessToken, "token-A")
    }
}

/// In-memory Keychain stand-in. Like the real one, a failed write leaves the previous value in place.
final class FakeCredentialStore: JellyfinCredentialStoring, @unchecked Sendable {
    private struct State {
        var values: [String: String] = [:]
        var savesFail = false
        var deletesFail = false
        var readsFail = false
    }

    struct Unavailable: Error {}

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Called before and after each write (main thread only).
    var onAccess: (() -> Void)?

    var values: [String: String] { state.withLock { $0.values } }

    func setFailures(saves: Bool, deletes: Bool) {
        state.withLock { ($0.savesFail, $0.deletesFail) = (saves, deletes) }
    }

    /// A Keychain that cannot tell whether a value is there.
    func setReadsFail(_ fail: Bool) { state.withLock { $0.readsFail = fail } }

    func save(_ value: String, forKey key: String) -> Bool {
        onAccess?()
        defer { onAccess?() }
        return state.withLock { state in
            guard !state.savesFail else { return false }
            state.values[key] = value
            return true
        }
    }

    func load(forKey key: String) -> String? {
        state.withLock { $0.readsFail ? nil : $0.values[key] }
    }

    func erase(forKey key: String) throws {
        guard delete(forKey: key), !state.withLock({ $0.readsFail }) else { throw Unavailable() }
    }

    func delete(forKey key: String) -> Bool {
        state.withLock { state in
            guard !state.deletesFail else { return false }
            state.values[key] = nil
            return true
        }
    }
}
