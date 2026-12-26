import JellyfinSDK
@testable import ShioriCore
import XCTest

/// The sign-in screen signs in through the SDK; the result must be the login the library already knows.
@MainActor
final class JellyfinSDKLoginTests: XCTestCase {
    private var server: MockJellyfinServer!
    private var defaults = UserDefaults()
    private var credentials = FakeCredentialStore()
    private var client: ShioriCore.JellyfinClient!

    override func setUp() async throws {
        let suite = "jellyfin-sdk-login-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        credentials = FakeCredentialStore()
        let server = MockJellyfinServer(items: [:])
        self.server = server
        client = launch()
        addTeardownBlock {
            server.stop()
            UserDefaults().removePersistentDomain(forName: suite)
        }
    }

    private func launch() -> ShioriCore.JellyfinClient {
        ShioriCore.JellyfinClient(
            sessionConfiguration: MockJellyfinServer.sessionConfiguration(),
            defaults: defaults,
            credentialStore: credentials,
        )
    }

    private func passwordLogin(from discovered: DiscoveredServer) async throws -> AuthenticatedSession {
        try await client.loginProvider.authenticate(
            serverURL: discovered.serverURL,
            serverInfo: discovered.info,
            username: "reader",
            password: "secret",
        )
    }

    func testTheScreensPasswordLoginMatchesTheClientsOwnSignIn() async throws {
        let direct = try await client.authenticate(serverURL: server.url, username: "reader", password: "secret")

        let discovered = try await client.loginProvider.discoverServer(rawInput: server.url)
        let login = try await passwordLogin(from: discovered)
        XCTAssertNil(client.session, "Checking a password signs nobody in")
        XCTAssertTrue(credentials.values.isEmpty)

        try client.installSession(login)
        XCTAssertEqual(client.session, direct.serverSession)
        for current in try [XCTUnwrap(client), launch()] {
            XCTAssertEqual(current.session, direct.serverSession)
            XCTAssertEqual(current.accessToken, "token-reader")
        }
        XCTAssertEqual(credentials.values, [ShioriCore.JellyfinClient.tokenKeychainKey: "token-reader"])
    }

    /// The screen reports the thrown error and stays open, so nothing may look signed in.
    func testTheScreensLoginThatCannotBeStoredIsNotInstalled() async throws {
        let discovered = try await client.loginProvider.discoverServer(rawInput: server.url)
        let login = try await passwordLogin(from: discovered)
        credentials.setFailures(saves: true, deletes: false)

        XCTAssertThrowsError(try client.installSession(login)) { error in
            XCTAssertEqual(error as? JellyfinStorageError, .credentialsNotSaved)
        }
        XCTAssertNil(client.session)
        XCTAssertNil(client.accessToken)
        XCTAssertNil(launch().session)
    }

    func testTheScreenIdentifiesItselfLikeTheClient() async throws {
        let discovered = try await client.loginProvider.discoverServer(rawInput: server.url)
        _ = try await passwordLogin(from: discovered)

        for request in server.authenticationRequests {
            let authorization = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(authorization.contains("Client=\"Shiori\""), authorization)
            XCTAssertTrue(authorization.contains("DeviceId=\"\(client.deviceId)\""), authorization)
            XCTAssertFalse(authorization.contains("Token="))
        }
    }

    func testTheScreensQuickConnectLoginInstalls() async throws {
        let discovered = try await client.loginProvider.discoverServer(rawInput: server.url)
        XCTAssertTrue(discovered.quickConnectEnabled)
        let pending = try await client.loginProvider.initiateQuickConnect(serverURL: discovered.serverURL)

        server.approveQuickConnect(user: "phone")
        let status = try await client.loginProvider.pollQuickConnect(pending, serverInfo: discovered.info)
        guard case let .authenticated(login) = status else { return XCTFail("\(status)") }
        try client.installSession(login)

        XCTAssertEqual(launch().session?.userId, "id-phone")
        XCTAssertEqual(launch().session?.serverId, "srv-1")
        XCTAssertEqual(launch().accessToken, "token-phone")
    }

    /// An account keeps its library scope when it signs in again with what the screen knows about its server.
    func testSigningInAgainKeepsTheLibraryScope() async throws {
        let first = try await client.signIn(serverURL: server.url, username: "reader", password: "secret")
        let url = try XCTUnwrap(URL(string: first.serverURL))
        let login = try await client.loginProvider.authenticate(
            serverURL: url,
            serverInfo: PublicServerInfo(id: first.serverId, serverName: first.serverName),
            username: "reader",
            password: "secret",
        )
        try client.installSession(login)

        let again = try XCTUnwrap(client.session)
        XCTAssertEqual(again, first)
        XCTAssertEqual(JellyfinLibraryScope(session: again), JellyfinLibraryScope(session: first))
    }

    func testAServerWithoutAnIdGetsTheOneDerivedFromItsAddress() throws {
        let url = try XCTUnwrap(URL(string: "http://nas.local:8096"))
        let account = JellyfinAccount(serverURL: url, serverId: "", userId: "u", username: "reader")
        try client.installSession(AuthenticatedSession(account: account, accessToken: "token"))

        XCTAssertEqual(
            client.session?.serverId,
            ShioriCore.JellyfinClient.resolvedServerId(
                authServerId: nil, publicInfoId: nil, serverURL: url.absoluteString,
            ),
        )
        XCTAssertEqual(client.session?.serverName, "Jellyfin")
    }

    func testAPublicHostSpelledAsANumberIsNotLocal() {
        XCTAssertFalse(ShioriCore.JellyfinClient.isLocalOrPrivateHost("134744072"))
        XCTAssertEqual(ShioriCore.JellyfinClient.normalizeServerURL("134744072"), "https://134744072")
    }
}
