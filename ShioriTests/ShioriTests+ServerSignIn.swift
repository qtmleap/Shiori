import JellyfinSDK
import JellyfinSDKUI
@testable import Shiori
import ShioriCore
import XCTest

/// Records what happens around an accepted login.
@MainActor
final class SignInHarness {
    let client: ShioriCore.JellyfinClient
    var syncOutcome: JellyfinSyncOutcome = .completed(JellyfinReconciliationSummary())
    private(set) var events: [String] = []
    private(set) var syncFailures: [String] = []

    init(client: ShioriCore.JellyfinClient? = nil) {
        self.client = client ?? ShioriCore.JellyfinClient(restorePersistedSession: false)
    }

    func signIn() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example"))
        let account = JellyfinAccount(serverURL: url, serverId: "server", userId: "user-id", username: "reader")
        let signIn = ServerSignIn(
            client: client,
            syncLibrary: {
                self.events.append("sync as \(self.client.session?.username ?? "nobody")")
                return self.syncOutcome
            },
            reportSyncFailure: { self.syncFailures.append($0) },
            finish: { self.events.append("finish") },
        )
        try await signIn.complete(AuthenticatedSession(account: account, accessToken: "token"))
    }
}

/// A Keychain that refuses every write.
private struct UnwritableCredentialStore: JellyfinCredentialStoring {
    func save(_: String, forKey _: String) -> Bool { false }
    func load(forKey _: String) -> String? { nil }
    func delete(forKey _: String) -> Bool { true }
    func erase(forKey _: String) throws {}
}

@MainActor
extension ShioriTests {
    func testLoginThatCannotBeStoredThrowsAndNeitherSyncsNorFinishes() async throws {
        let suite = "server-sign-in-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let harness = SignInHarness(client: ShioriCore.JellyfinClient(
            restorePersistedSession: false,
            persistSession: true,
            defaults: defaults,
            credentialStore: UnwritableCredentialStore(),
        ))

        do {
            try await harness.signIn()
            XCTFail("An unsaved login must not look signed in")
        } catch {
            // `Shiori.app` and `ShioriTests.xctest` each link `JellyfinSDK` statically, so dynamic
            // `as?` casts across the test-host boundary can fail on Xcode 26; compare case identity
            // and localized description instead.
            XCTAssertEqual(
                String(reflecting: error),
                String(reflecting: JellyfinStorageError.credentialsNotSaved),
            )
            XCTAssertEqual(
                error.localizedDescription,
                JellyfinStorageError.credentialsNotSaved.localizedDescription,
            )
        }
        XCTAssertEqual(harness.events, [])
        XCTAssertNil(harness.client.session)
        XCTAssertNil(harness.client.accessToken)
    }

    func testAcceptedLoginIsInstalledBeforeTheFirstSyncAndThenFinishes() async throws {
        let harness = SignInHarness()
        try await harness.signIn()
        XCTAssertEqual(harness.events, ["sync as reader", "finish"])
        XCTAssertEqual(harness.client.session?.serverURL, "https://media.example")
        XCTAssertEqual(harness.client.session?.serverId, "server")
        XCTAssertEqual(harness.client.session?.userId, "user-id")
        XCTAssertEqual(harness.client.accessToken, "token")
        XCTAssertEqual(harness.syncFailures, [])
    }

    func testFailedFirstSyncIsReportedOnceAndSignInStillFinishes() async throws {
        let harness = SignInHarness()
        harness.syncOutcome = .failed("offline")
        try await harness.signIn()
        XCTAssertEqual(harness.syncFailures, [SyncFeedback.errorMessage(for: .failed("offline"))])
        XCTAssertEqual(harness.events.last, "finish")
        XCTAssertNotNil(harness.client.session)
    }

    func testSignInFlowStartsAtTheCurrentServerAndReauthenticatesAnExpiredLogin() {
        let session = JellyfinServerSession(
            serverURL: "https://media.example",
            serverName: "Shelf",
            serverId: "server",
            userId: "user-id",
            username: "reader",
            deviceId: "device",
        )

        guard case .standard(nil) = ServerSignIn.loginMode(session: nil, isExpired: false) else {
            return XCTFail("A first sign-in starts blank")
        }
        guard case let .standard(initial) = ServerSignIn.loginMode(session: session, isExpired: false) else {
            return XCTFail("A valid login starts at the server address")
        }
        XCTAssertEqual(initial?.absoluteString, session.serverURL)
        guard case let .reauthenticate(server, url, username, message, locksServer) = ServerSignIn.loginMode(
            session: session, isExpired: true,
        ) else { return XCTFail("A refused login signs in again") }
        XCTAssertEqual(server.id, session.serverId)
        XCTAssertEqual(server.serverName, session.serverName)
        XCTAssertEqual(url.absoluteString, session.serverURL)
        XCTAssertEqual(username, session.username)
        XCTAssertEqual(message, SyncFeedback.authenticationExpiredMessage)
        XCTAssertFalse(locksServer, "A server that moved can still be entered")
    }
}
