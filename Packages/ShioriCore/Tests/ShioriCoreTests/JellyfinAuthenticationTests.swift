@testable import ShioriCore
import XCTest

@MainActor
final class JellyfinAuthenticationTests: XCTestCase {
    private var server: MockJellyfinServer!
    private var defaults = UserDefaults()
    private var credentials = FakeCredentialStore()
    private var client: JellyfinClient!

    private let info = JellyfinPublicInfo(localAddress: nil, serverName: "Mock", version: nil, productName: nil, id: "info-id")

    override func setUp() async throws {
        let suite = "jellyfin-authentication-tests-\(UUID().uuidString)"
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

    /// A client over the same storage, i.e. a relaunch.
    private func launch() -> JellyfinClient {
        JellyfinClient(
            sessionConfiguration: MockJellyfinServer.sessionConfiguration(),
            defaults: defaults,
            credentialStore: credentials,
        )
    }

    @discardableResult
    private func logIn(user: String = "reader", password: String = "secret") async throws -> JellyfinServerSession {
        try await client.authenticateByName(serverURL: server.url, serverInfo: info, username: user, password: password)
    }

    /// The HTTP status reported to the user, or `nil` for any other outcome.
    private func httpStatus(_ operation: () async throws -> some Sendable) async -> Int? {
        do {
            _ = try await operation()
            return nil
        } catch let JellyfinError.httpError(status, _) {
            return status
        } catch {
            return nil
        }
    }

    // MARK: Password

    func testPasswordLoginCreatesAndPersistsTheSession() async throws {
        let session = try await logIn()

        XCTAssertEqual(session, JellyfinServerSession(
            serverURL: server.url,
            serverName: "Mock",
            serverId: "srv-1",
            userId: "id-reader",
            username: "reader",
            deviceId: client.deviceId,
        ))
        for current in try [XCTUnwrap(client), launch()] {
            XCTAssertEqual(current.session, session)
            XCTAssertEqual(current.accessToken, "token-reader")
            XCTAssertTrue(current.isConnected)
        }
    }

    func testRejectedLoginReportsTheStatus() async {
        let wrongPassword = await httpStatus { try await logIn(password: "wrong") }
        XCTAssertEqual(wrongPassword, 401)
        for status in [403, 410, 500, 503] {
            server.authentication.withLock { $0.forcedLoginAnswer = (status, #"{"title":"Nope"}"#) }
            let reported = await httpStatus { try await logIn() }
            XCTAssertEqual(reported, status)
        }
        XCTAssertFalse(client.isConnected)
        XCTAssertTrue(credentials.values.isEmpty)
    }

    func testFailedLoginsPreserveTheExistingSession() async throws {
        let session = try await logIn()
        let epoch = client.sessionEpoch
        let answers = [(401, ""), (500, "oops"), (200, "<html>proxy login</html>"), (200, #"{"User":{"Id":"x","Name":"x"}}"#)]
        for answer in answers {
            server.authentication.withLock { $0.forcedLoginAnswer = answer }
            do {
                try await logIn(user: "other")
                XCTFail("password login succeeded with \(answer)")
            } catch {}
            do {
                _ = try await client.authenticateWithQuickConnect(
                    serverURL: server.url, serverInfo: info, secret: MockJellyfinServer.quickConnectSecret,
                )
                XCTFail("Quick Connect login succeeded with \(answer)")
            } catch {}

            XCTAssertEqual(client.sessionEpoch, epoch)
            for current in try [XCTUnwrap(client), launch()] {
                XCTAssertEqual(current.session, session)
                XCTAssertEqual(current.accessToken, "token-reader")
            }
        }
    }

    /// Signing in elsewhere must not hand the current account's token to that server.
    func testLoginRequestsIdentifyTheDeviceButNeverSendTheCurrentToken() async throws {
        try await logIn()
        try await logIn()

        let requests = server.authenticationRequests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            let authorization = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(authorization.contains("DeviceId=\"\(client.deviceId)\""))
            XCTAssertFalse(authorization.contains("Token="))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Emby-Token"))
        }
    }

    // MARK: Checking a Login Without Signing In

    func testAuthenticatingChangesNothingBeforeTheSessionIsInstalled() async throws {
        server.approveQuickConnect(user: "phone")
        server.authentication.withLock { $0.passwords["other"] = "secret" }
        try await logIn()
        let (before, epoch, stored) = (client.session, client.sessionEpoch, credentials.values)
        var changes = 0
        client.addSessionChangeObserver { changes += 1 }

        let byPassword = try await client.authenticate(serverURL: server.url, username: "other", password: "secret")
        let byCode = try await client.authenticate(
            serverURL: server.url, serverInfo: info, quickConnectSecret: MockJellyfinServer.quickConnectSecret,
        )
        XCTAssertEqual(byPassword.accessToken, "token-other")
        XCTAssertEqual(byPassword.serverSession.username, "other")
        XCTAssertEqual(byCode.accessToken, "token-phone")
        for current in try [XCTUnwrap(client), launch()] {
            XCTAssertEqual(current.session, before)
            XCTAssertEqual(current.accessToken, "token-reader")
        }
        XCTAssertEqual(client.sessionEpoch, epoch)
        XCTAssertEqual(credentials.values, stored)
        XCTAssertEqual(changes, 0)

        try client.installSession(byPassword)
        for current in try [XCTUnwrap(client), launch()] {
            XCTAssertEqual(current.session, byPassword.serverSession)
            XCTAssertEqual(current.accessToken, "token-other")
        }
        XCTAssertEqual(changes, 1)
    }

    func testCancelledSignInsDoNotReplaceTheLogin() async throws {
        let session = try await logIn()
        server.approveQuickConnect(user: "phone")
        let (client, info, url) = try (XCTUnwrap(client), info, server.url)
        let attempts = [
            Task {
                try await client.authenticateWithQuickConnect(
                    serverURL: url, serverInfo: info, secret: MockJellyfinServer.quickConnectSecret,
                )
            },
            Task { try await client.signIn(serverURL: url, username: "reader", password: "secret") },
        ]
        for attempt in attempts {
            attempt.cancel()
            guard case .failure = await attempt.result else { return XCTFail("signed in") }
        }
        XCTAssertEqual(client.session, session)
        XCTAssertEqual(client.accessToken, "token-reader")
    }

    func testSignInProbesTheServerAndInstallsTheSession() async throws {
        let session = try await client.signIn(serverURL: " \(server.url)/ ", username: "reader", password: "secret")
        XCTAssertEqual(session.serverURL, server.url)
        XCTAssertEqual(launch().session, session)
    }

    // MARK: Quick Connect

    func testQuickConnectFromCodeToSession() async throws {
        let started = try await client.initiateQuickConnect(serverURL: server.url)
        XCTAssertEqual(started.code, "123456")
        XCTAssertEqual(started.authenticated, false)

        // Not approved yet: polling stays pending and the secret cannot be exchanged.
        let pending = try await client.checkQuickConnect(serverURL: server.url, secret: started.secret)
        XCTAssertEqual(pending.authenticated, false)
        let early = await httpStatus {
            try await client.authenticateWithQuickConnect(serverURL: server.url, serverInfo: info, secret: started.secret)
        }
        XCTAssertEqual(early, 401)
        XCTAssertFalse(client.isConnected)

        server.approveQuickConnect(user: "phone")
        let approved = try await client.checkQuickConnect(serverURL: server.url, secret: started.secret)
        XCTAssertEqual(approved.authenticated, true)
        XCTAssertFalse(client.isConnected, "polling alone does not sign in")

        let session = try await client.authenticateWithQuickConnect(
            serverURL: server.url, serverInfo: info, secret: approved.secret,
        )
        XCTAssertEqual(session.userId, "id-phone")
        XCTAssertEqual(session.serverId, "srv-1")
        XCTAssertEqual(launch().session, session)
        XCTAssertEqual(launch().accessToken, "token-phone")
    }

    func testUnknownQuickConnectSecretReportsTheStatus() async {
        let status = await httpStatus { try await client.checkQuickConnect(serverURL: server.url, secret: "expired") }
        XCTAssertEqual(status, 404)
    }

    func testDisabledQuickConnectIsReportedWithoutRequestingACode() async {
        server.authentication.withLock { $0.isQuickConnectEnabled = false }
        do {
            _ = try await client.initiateQuickConnect(serverURL: server.url)
            XCTFail("expected an error")
        } catch JellyfinError.quickConnectDisabled {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(server.authenticationRequests.map { $0.url?.lastPathComponent }, ["Enabled"])
    }

    func testUnreachableServerIsNotReportedAsDisabledQuickConnect() async throws {
        for status in [500, 503] {
            server.authentication.withLock { $0.quickConnectStatus = status }
            let reported = await httpStatus { try await client.initiateQuickConnect(serverURL: server.url) }
            XCTAssertEqual(reported, status)
        }
        server.authentication.withLock { $0.quickConnectStatus = 404 }
        let isEnabled = try await client.isQuickConnectEnabled(serverURL: server.url)
        XCTAssertFalse(isEnabled, "a server without the feature")

        server.stop()
        do {
            _ = try await client.initiateQuickConnect(serverURL: server.url)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost, "\(error)")
        }
    }

    // MARK: Server URL

    func testServerURLNormalization() {
        let table: [(raw: String, expected: String?)] = [
            ("jf.example.com", "https://jf.example.com"),
            ("  jf.example.com:8096\n", "https://jf.example.com:8096"),
            ("http://jf.example.com", "http://jf.example.com"),
            ("https://jf.example.com/", "https://jf.example.com"),
            ("HTTPS://jf.example.com", "HTTPS://jf.example.com"),
            ("jf.example.com/jellyfin/", "https://jf.example.com/jellyfin"),
            ("media.domain.org:8096/jellyfin", "https://media.domain.org:8096/jellyfin"),
            ("localhost:8096", "http://localhost:8096"),
            ("nas", "http://nas"),
            ("NAS.local/jellyfin", "http://NAS.local/jellyfin"),
            ("media.lan", "http://media.lan"),
            ("jf.home", "http://jf.home"),
            ("jf.home.arpa:8096", "http://jf.home.arpa:8096"),
            ("jf.internal", "http://jf.internal"),
            ("notlocal.lan.example.com", "https://notlocal.lan.example.com"),
            ("8.8.8.8", "https://8.8.8.8"),
            ("203.0.113.7:8096/jellyfin", "https://203.0.113.7:8096/jellyfin"),
            ("http://8.8.8.8", "http://8.8.8.8"),
            ("[2001:4860:4860::8888]:8096", "https://[2001:4860:4860::8888]:8096"),
            ("https://example.com/media/jellyfin//", "https://example.com/media/jellyfin"),
            ("192.168.1.10", "http://192.168.1.10"),
            ("192.168.1.10:8096/", "http://192.168.1.10:8096"),
            ("[::1]:8096", "http://[::1]:8096"),
            ("http://[fe80::1]:8096/jellyfin/", "http://[fe80::1]:8096/jellyfin"),
            ("", nil),
            (" \n ", nil),
            ("http://", nil),
            ("https:///", nil),
        ]
        for (raw, expected) in table {
            XCTAssertEqual(JellyfinClient.normalizeServerURL(raw), expected, "input: \(raw)")
        }
    }

    func testOnlyAddressesOutsideThePublicInternetDefaultToHTTP() {
        let hosts: [(isPrivate: Bool, addresses: [String])] = [
            (true, [
                "10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.255", "192.168.0.1", "127.0.0.1", "169.254.1.1",
                "100.64.0.1", "100.127.255.255", "::1", "fe80::1", "febf::1", "fe80::1%en0", "fd7a:115c:a1e0::1",
                "::ffff:192.168.1.10",
            ]),
            (false, [
                "9.255.255.255", "11.0.0.1", "172.15.255.255", "172.32.0.1", "192.167.1.1", "192.169.1.1", "169.253.1.1",
                "100.63.255.255", "100.128.0.1", "1.1.1.1", "2606:4700::1111", "fec0::1", "::ffff:8.8.8.8", "::2",
            ]),
        ]
        for (isPrivate, addresses) in hosts {
            for address in addresses {
                XCTAssertEqual(JellyfinClient.isLocalOrPrivateHost(address), isPrivate, address)
            }
        }
    }

    func testProbeKeepsTheReverseProxySubpath() async throws {
        let probe = try await client.fetchPublicInfo(serverURL: " \(server.url)/jellyfin/ ")
        XCTAssertEqual(probe.normalizedURL, "\(server.url)/jellyfin")
        XCTAssertEqual(probe.info.serverName, "Mock")

        let session = try await client.authenticateByName(
            serverURL: probe.normalizedURL, serverInfo: probe.info, username: "reader", password: "secret",
        )
        XCTAssertEqual(session.serverURL, probe.normalizedURL)
        XCTAssertEqual(
            server.authenticationRequests.map { $0.url?.path },
            ["/jellyfin/System/Info/Public", "/jellyfin/Users/AuthenticateByName"],
        )
    }

    func testProbeRejectsAnInvalidURLWithoutARequest() async {
        do {
            _ = try await client.fetchPublicInfo(serverURL: "   ")
            XCTFail("expected an error")
        } catch JellyfinError.invalidURL {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertTrue(server.authenticationRequests.isEmpty)
    }
}
