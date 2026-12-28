import JellyfinSDK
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
    private func launch() -> ShioriCore.JellyfinClient {
        ShioriCore.JellyfinClient(defaults: defaults, credentialStore: credentials)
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

    private func assertSignedOut(_ client: ShioriCore.JellyfinClient, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(client.session, file: file, line: line)
        XCTAssertNil(client.accessToken, file: file, line: line)
        XCTAssertFalse(client.isConnected, file: file, line: line)
    }

    func testSavedSessionIsRestoredByNextLaunch() throws {
        let first = launch()
        assertSignedOut(first)
        try first.saveSession(session("A"), token: "token-A")

        let second = launch()
        XCTAssertEqual(second.session, session("A"))
        XCTAssertEqual(second.accessToken, "token-A")
        XCTAssertTrue(second.isConnected)
        XCTAssertEqual(second.deviceId, first.deviceId)
    }

    func testAccountSwitchReplacesMetadataAndToken() throws {
        let client = launch()
        try client.saveSession(session("A"), token: "token-A")
        try client.saveSession(session("B"), token: "token-B")

        for current in [client, launch()] {
            XCTAssertEqual(current.session, session("B"))
            XCTAssertEqual(current.accessToken, "token-B")
        }
    }

    /// Relaunches right before and right after every token write, as if the app had been killed there.
    func testInterruptedAccountSwitchNeverMixesAccounts() throws {
        let client = launch()
        try client.saveSession(session("A"), token: "token-A")

        var restored: [String] = []
        credentials.onAccess = { [unowned self] in
            let relaunched = launch()
            restored.append("\(relaunched.session?.username ?? "-")/\(relaunched.accessToken ?? "-")")
        }
        try client.saveSession(session("B"), token: "token-B")
        credentials.onAccess = nil

        XCTAssertEqual(restored.count, 2)
        for state in restored {
            XCTAssertTrue(["-/-", "A/token-A", "B/token-B"].contains(state), "mixed accounts: \(state)")
        }
    }

    func testFailedFirstSaveThrowsAndSignsNobodyIn() throws {
        let client = launch()
        var changes = 0
        client.addSessionChangeObserver { changes += 1 }
        let epoch = client.sessionEpoch
        credentials.setFailures(saves: true, deletes: false)

        assertNotSaved { try client.saveSession(self.session("A"), token: "token-A") }
        assertSignedOut(client)
        assertSignedOut(launch())
        XCTAssertNil(defaults.data(forKey: ShioriCore.JellyfinClient.sessionStorageKey))
        XCTAssertTrue(credentials.values.isEmpty)
        XCTAssertEqual(client.sessionEpoch, epoch)
        XCTAssertEqual(changes, 0)

        // Storage recovers: the next login persists normally.
        credentials.setFailures(saves: false, deletes: false)
        try client.saveSession(session("A"), token: "token-A")
        XCTAssertEqual(launch().session, session("A"))
    }

    func testFailedAccountSwitchKeepsThePreviousLogin() throws {
        let client = launch()
        try client.saveSession(session("A"), token: "token-A")
        client.markAuthenticationExpired()
        var changes = 0
        client.addSessionChangeObserver { changes += 1 }
        let epoch = client.sessionEpoch
        credentials.setFailures(saves: true, deletes: false)

        assertNotSaved { try client.saveSession(self.session("B"), token: "token-B") }
        for current in [client, launch()] {
            XCTAssertEqual(current.session, session("A"))
            XCTAssertEqual(current.accessToken, "token-A")
        }
        XCTAssertTrue(client.isAuthenticationExpired)
        XCTAssertEqual(client.sessionEpoch, epoch)
        XCTAssertEqual(changes, 0)
    }

    /// Without its token the previous login would be gone after a relaunch, so it must not stay active either.
    func testFailedSaveSignsOutWhenThePreviousTokenCannotBeRead() throws {
        for deletesFail in [false, true] {
            credentials.setFailures(saves: false, deletes: false)
            let client = launch()
            try client.saveSession(session("A"), token: "token-A")
            credentials.setFailures(saves: true, deletes: deletesFail)
            credentials.setReadsFail(true)

            assertNotSaved { try client.saveSession(self.session("B"), token: "token-B") }
            assertSignedOut(client)
            XCTAssertNil(defaults.data(forKey: ShioriCore.JellyfinClient.sessionStorageKey))
            credentials.setReadsFail(false)
            assertSignedOut(launch())
        }
    }

    private func assertNotSaved(_ save: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try save(), file: file, line: line) { error in
            XCTAssertEqual(error as? JellyfinStorageError, .credentialsNotSaved, file: file, line: line)
        }
    }

    func testSignOutClearsMetadataAndCredentials() throws {
        let client = launch()
        try client.saveSession(session("A"), token: "token-A")
        client.signOut()

        assertSignedOut(client)
        XCTAssertNil(defaults.data(forKey: ShioriCore.JellyfinClient.sessionStorageKey))
        XCTAssertTrue(credentials.values.isEmpty)
        assertSignedOut(launch())
    }

    func testNonPersistingClientLeavesStorageUntouched() throws {
        try launch().saveSession(session("A"), token: "token-A")

        let ephemeral = ShioriCore.JellyfinClient(
            restorePersistedSession: false,
            defaults: defaults,
            credentialStore: credentials,
        )
        assertSignedOut(ephemeral)
        try ephemeral.saveSession(session("B"), token: "token-B")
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
    /// Called on the reading thread after each `read(forKey:)`, before it returns.
    var onRead: (@Sendable () -> Void)?

    var values: [String: String] {
        state.withLock { $0.values }
    }

    func setFailures(saves: Bool, deletes: Bool) {
        state.withLock { ($0.savesFail, $0.deletesFail) = (saves, deletes) }
    }

    /// A Keychain that cannot tell whether a value is there.
    func setReadsFail(_ fail: Bool) {
        state.withLock { $0.readsFail = fail }
    }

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

    func read(forKey key: String) -> KeychainReadResult {
        let result: KeychainReadResult = state.withLock { state in
            guard !state.readsFail else { return .error(errSecInteractionNotAllowed) }
            return state.values[key].map(KeychainReadResult.found) ?? .notFound
        }
        onRead?()
        return result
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
