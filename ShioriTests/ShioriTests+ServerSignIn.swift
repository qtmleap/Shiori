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
    /// Runs while the first sync is under way.
    var duringSync: @MainActor () async -> Void = {}

    init(client: ShioriCore.JellyfinClient? = nil) {
        self.client = client ?? ShioriCore.JellyfinClient(restorePersistedSession: false)
    }

    var signInHandler: ServerSignIn {
        ServerSignIn(
            client: client,
            syncLibrary: {
                self.events.append("sync as \(self.client.session?.username ?? "nobody")")
                await self.duringSync()
                return self.syncOutcome
            },
            reportSyncFailure: { self.syncFailures.append($0) },
            finish: { self.events.append("finish") },
        )
    }

    func signIn() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example"))
        let account = JellyfinAccount(serverURL: url, serverId: "server", userId: "user-id", username: "reader")
        try await signInHandler.complete(AuthenticatedSession(account: account, accessToken: "token"))
    }

    /// The SDK's sign-in flow wired up like `ServerConnectionView`, at the credentials of an already known server.
    func makeModel(provider: any JellyfinAuthProvider) throws -> JellyfinLoginModel {
        let signIn = signInHandler
        let configuration = try JellyfinLoginConfiguration(
            appName: "Shiori",
            mode: .reauthenticate(
                server: PublicServerInfo(id: "server", serverName: "Shelf"),
                serverURL: XCTUnwrap(URL(string: "https://media.example")),
                locksServer: false,
            ),
            onAuthenticated: { try await signIn.complete($0) },
        )
        return JellyfinLoginModel(configuration: configuration, provider: provider)
    }
}

/// Answers a password sign-in only when the test says so, even when the attempt was cancelled meanwhile.
@MainActor
private final class HeldAuthProvider: JellyfinAuthProvider {
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

    func isWaiting(for username: String) -> Bool {
        waiting[username] != nil
    }

    func answer(_ username: String) {
        waiting.removeValue(forKey: username)?.resume()
    }

    func authenticate(
        serverURL: URL, serverInfo: PublicServerInfo?, username: String, password _: String,
    ) async throws -> AuthenticatedSession {
        await withCheckedContinuation { waiting[username] = $0 }
        let account = JellyfinAccount(
            serverURL: serverURL, serverId: serverInfo?.id, userId: "id-\(username)", username: username,
        )
        return AuthenticatedSession(account: account, accessToken: "token-\(username)")
    }

    func discoverServer(rawInput _: String) async throws -> DiscoveredServer {
        throw CancellationError()
    }

    func initiateQuickConnect(serverURL _: URL) async throws -> QuickConnectSession {
        throw CancellationError()
    }

    func pollQuickConnect(
        _: QuickConnectSession, serverInfo _: PublicServerInfo?,
    ) async throws -> QuickConnectPollStatus {
        throw CancellationError()
    }
}

/// Fails every request, as cancelled unless told otherwise.
private struct FailingAuthProvider: JellyfinAuthProvider {
    var error: any Error = CancellationError()

    func discoverServer(rawInput _: String) async throws -> DiscoveredServer {
        throw error
    }

    func authenticate(
        serverURL _: URL, serverInfo _: PublicServerInfo?, username _: String, password _: String,
    ) async throws -> AuthenticatedSession {
        throw error
    }

    func initiateQuickConnect(serverURL _: URL) async throws -> QuickConnectSession {
        throw error
    }

    func pollQuickConnect(
        _: QuickConnectSession, serverInfo _: PublicServerInfo?,
    ) async throws -> QuickConnectPollStatus {
        throw error
    }
}

/// A Keychain that refuses every write.
private struct UnwritableCredentialStore: JellyfinCredentialStoring {
    func save(_: String, forKey _: String) -> Bool {
        false
    }

    func load(forKey _: String) -> String? {
        nil
    }

    func delete(forKey _: String) -> Bool {
        true
    }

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

    // MARK: - Interrupted attempts

    func testADismissedAttemptNeverSignsInWhenItsAnswerArrivesLate() async throws {
        let harness = SignInHarness()
        let provider = HeldAuthProvider()
        let model = try harness.makeModel(provider: provider)
        model.username = "reader"
        let attempt = try XCTUnwrap(model.signIn())
        try await waitUntil("request") { provider.isWaiting(for: "reader") }

        // What the sign-in screen does for its Cancel button and when it disappears.
        model.cancel()
        XCTAssertFalse(model.isBusy)
        provider.answer("reader")
        await attempt.value

        XCTAssertEqual(harness.events, [])
        XCTAssertNil(harness.client.session)
        XCTAssertNil(model.errorMessage)
    }

    func testACancelledRequestShowsNoErrorAndCanBeRepeated() async throws {
        let harness = SignInHarness()
        let provider = FailingAuthProvider()
        let model = try harness.makeModel(provider: provider)
        model.username = "reader"
        await model.signIn()?.value

        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.events, [])
        XCTAssertNil(harness.client.session)
        XCTAssertTrue(model.canSignIn)
    }

    func testASupersededAttemptCannotReplaceTheNewerLogin() async throws {
        let harness = SignInHarness()
        let provider = HeldAuthProvider()
        let model = try harness.makeModel(provider: provider)
        model.username = "first"
        let first = try XCTUnwrap(model.signIn())
        try await waitUntil("first request") { provider.isWaiting(for: "first") }
        XCTAssertNil(model.signIn(), "Only one attempt at a time")
        model.cancel()

        model.username = "second"
        let second = try XCTUnwrap(model.signIn())
        try await waitUntil("second request") { provider.isWaiting(for: "second") }
        provider.answer("second")
        await second.value
        provider.answer("first")
        await first.value

        XCTAssertEqual(harness.events, ["sync as second", "finish"])
        XCTAssertEqual(harness.client.session?.username, "second")
        XCTAssertEqual(harness.client.accessToken, "token-second")
    }

    // MARK: - First sync

    func testTheScreenClosesOnlyAfterTheFirstSyncAndDismissingMeanwhileKeepsTheLogin() async throws {
        let harness = SignInHarness()
        let provider = HeldAuthProvider()
        let model = try harness.makeModel(provider: provider)
        var eventsDuringSync: [String] = []
        var wasFinalizing = false
        harness.duringSync = {
            model.cancel()
            await Task.yield()
            eventsDuringSync = harness.events
            wasFinalizing = model.isFinalizing
        }
        model.username = "reader"
        let attempt = try XCTUnwrap(model.signIn())
        try await waitUntil("request") { provider.isWaiting(for: "reader") }
        provider.answer("reader")
        await attempt.value

        XCTAssertEqual(eventsDuringSync, ["sync as reader"])
        XCTAssertTrue(wasFinalizing, "A login that is being stored cannot be cancelled")
        XCTAssertEqual(harness.events, ["sync as reader", "finish"])
        XCTAssertEqual(harness.client.session?.username, "reader")
        XCTAssertFalse(model.isBusy)
    }

    func testAnInterruptedFirstSyncStillFinishesTheSignIn() async throws {
        let cancelled = SignInHarness()
        cancelled.syncOutcome = .cancelled
        try await cancelled.signIn()
        XCTAssertEqual(cancelled.syncFailures, [])
        XCTAssertEqual(cancelled.events.last, "finish")

        let superseded = SignInHarness()
        superseded.syncOutcome = .sessionChanged
        try await superseded.signIn()
        XCTAssertEqual(superseded.syncFailures, [SyncFeedback.errorMessage(for: .sessionChanged)])
        XCTAssertEqual(superseded.events.last, "finish")
    }

    /// Shiori adds no message of its own, so the screen has to name each of these causes.
    func testTheScreenItselfTellsBlockedConnectionsApart() async throws {
        let errors: [JellyfinAPIError] = [
            .transportError(code: "x"), .insecureConnectionBlocked, .untrustedCertificate, .localNetworkDenied,
        ]
        var messages: Set<String> = []
        for error in errors {
            let harness = SignInHarness()
            let model = try harness.makeModel(provider: FailingAuthProvider(error: error))
            model.username = "reader"
            await model.signIn()?.value
            try messages.insert(XCTUnwrap(model.errorMessage, "\(error)"))
            XCTAssertNil(harness.client.session)
        }
        XCTAssertEqual(messages.count, errors.count, "\(messages)")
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
