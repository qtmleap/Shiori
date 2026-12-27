import Alamofire
import enum JellyfinSDK.JellyfinAPIError
@testable import ShioriCore
import XCTest

/// `JellyfinClient.send(_:baseURL:token:)`: what goes over the wire, and which errors come back.
@MainActor
final class JellyfinTransportTests: TransportProbeTestCase {
    private typealias Requests = JellyfinRequests

    private struct StrictEmpty: RequestType {
        typealias ResponseType = Empty

        let method = HTTPMethod.post
        let pathSegments = ["Strict"]
        let emptyResponseCodes: Set<Int> = [204]
    }

    private struct ThreadReporting: RequestType {
        struct ResponseType: Decodable, Sendable {
            let decodedOnMainThread: Bool

            init(from _: any Decoder) {
                decodedOnMainThread = Thread.isMainThread
            }
        }

        let method = HTTPMethod.get
        let pathSegments = ["Thread"]
    }

    private let update = JellyfinUserDataUpdate(playbackPositionTicks: 5, played: false, isFavorite: nil)

    // MARK: - Headers & Bodies

    func testBodylessRequestsCarryNeitherBodyNorContentType() async throws {
        let probe = makeProbe()
        let client = makeClient()
        func check(_ request: some RequestType, _ method: String, _ path: String, token: String?) async throws {
            let count = probe.requests.count
            // The answer does not matter here, only what was sent.
            _ = try? await client.send(request, baseURL: probe.url, token: token)
            XCTAssertEqual(probe.requests.count, count + 1, path)
            // The probe cannot tell an empty body from none, so the built request is checked too.
            let base = try JellyfinURLBuilder.validatedBaseURL(probe.url)
            let built = try request.asURLRequest(baseURL: base, encoder: JSONEncoder())
            XCTAssertEqual(built.httpMethod, method, path)
            XCTAssertNil(built.httpBody, path)
            XCTAssertNil(built.value(forHTTPHeaderField: "Content-Type"), path)
            let sent = try XCTUnwrap(probe.requests.last)
            XCTAssertEqual(sent.method, method, path)
            XCTAssertEqual(sent.url, probe.url + path)
            XCTAssertNil(sent.body, path)
            XCTAssertNil(sent.header("Content-Type"), path)
            XCTAssertEqual(sent.header("Accept"), "application/json", path)
            XCTAssertEqual(sent.header("Authorization"), client.authHeader(token: token), path)
            XCTAssertEqual(sent.header("X-Emby-Token"), token, path)
        }
        for token in [nil, "token-1"] {
            try await check(Requests.PublicInfo(), "GET", "/System/Info/Public", token: token)
            try await check(Requests.UserViews(userId: "u"), "GET", "/Users/u/Views", token: token)
            try await check(Requests.InitiateQuickConnect(), "POST", "/QuickConnect/Initiate", token: token)
            for (isFavorite, method) in [(true, "POST"), (false, "DELETE")] {
                let favorite = Requests.SetFavorite(userId: "u", itemId: "i", isFavorite: isFavorite)
                try await check(favorite, method, "/Users/u/FavoriteItems/i", token: token)
            }
            let unplayed = Requests.MarkUnplayed(userId: "u", itemId: "i")
            try await check(unplayed, "DELETE", "/Users/u/PlayedItems/i", token: token)
        }
        XCTAssertTrue(client.authHeader(token: nil).hasPrefix("MediaBrowser "))
    }

    func testRequestsWithABodySendJSON() async throws {
        let probe = makeProbe()
        let client = makeClient()
        _ = try await client.send(Requests.UpdateUserData(userId: "u", itemId: "i", update: update), baseURL: probe.url)
        _ = try? await client.send(Requests.AuthenticateWithQuickConnect(secret: "s"), baseURL: probe.url)

        XCTAssertEqual(probe.requests.map(\.method), ["POST", "POST"])
        XCTAssertEqual(probe.requests.map { $0.header("Content-Type") }, ["application/json", "application/json"])
        let sent = try JSONDecoder().decode(JellyfinUserDataUpdate.self, from: XCTUnwrap(probe.requests[0].body))
        XCTAssertEqual(sent.playbackPositionTicks, 5)
        XCTAssertEqual(probe.requests[1].body, Data(#"{"Secret":"s"}"#.utf8))
    }

    func testQueryIsAppendedOnlyWhenThereIsOne() throws {
        let base = try JellyfinURLBuilder.validatedBaseURL("https://jf.test/sub")
        let check = try Requests.CheckQuickConnect(secret: "a b&c").asURLRequest(baseURL: base, encoder: JSONEncoder())
        XCTAssertEqual(check.url?.absoluteString, "https://jf.test/sub/QuickConnect/Connect?secret=a%20b%26c")
        let info = try Requests.PublicInfo().asURLRequest(baseURL: base, encoder: JSONEncoder())
        XCTAssertEqual(info.url?.absoluteString, "https://jf.test/sub/System/Info/Public")
    }

    // MARK: - Paths

    func testSegmentsAreEscapedOnceBelowTheReverseProxyPath() throws {
        let escaped = [
            "a/b": "a%2Fb", "a?b": "a%3Fb", "a#b": "a%23b", "%2F": "%252F", "%2e%2e": "%252e%252e",
            "a b": "a%20b", "本": "%E6%9C%AC", "../x": "..%2Fx", "plain-1": "plain-1",
        ]
        let bases = [
            "https://jf.test": "https://jf.test", "https://jf.test/": "https://jf.test",
            "http://jf.test:8096/jellyfin": "http://jf.test:8096/jellyfin",
            "http://jf.test:8096/jellyfin/": "http://jf.test:8096/jellyfin",
            "https://jf.test/my%20jf": "https://jf.test/my%20jf",
        ]
        for (raw, prefix) in bases {
            let base = try JellyfinURLBuilder.validatedBaseURL(raw)
            for (segment, expected) in escaped {
                let request = Requests.UserData(userId: segment, itemId: segment)
                let url = try request.asURLRequest(baseURL: base, encoder: JSONEncoder()).url
                XCTAssertEqual(url?.absoluteString, "\(prefix)/Users/\(expected)/Items/\(expected)/UserData")
                let withQuery = Requests.UserItems(userId: segment, query: [("Limit", "1")])
                let queryURL = try withQuery.asURLRequest(baseURL: base, encoder: JSONEncoder()).url
                XCTAssertEqual(queryURL?.absoluteString, "\(prefix)/Users/\(expected)/Items?Limit=1")
            }
        }
    }

    func testUnsafeSegmentsAreRejectedBeforeAnythingIsSent() async throws {
        let probe = makeProbe()
        let client = makeClient()
        for segment in ["", ".", ".."] {
            await assertThrows(JellyfinError.invalidURL, "user \(segment)") {
                try await client.send(Requests.UserData(userId: segment, itemId: "i"), baseURL: probe.url)
            }
            await assertThrows(JellyfinError.invalidURL, "item \(segment)") {
                try await client.send(Requests.MarkUnplayed(userId: "u", itemId: segment), baseURL: probe.url)
            }
            try signIn(client, to: probe.url)
            XCTAssertNil(client.coverImageURL(itemId: segment), segment)
            await assertThrows(JellyfinError.invalidURL, "download \(segment)") {
                try client.downloadURLRequest(for: segment)
            }
        }
        let base = try JellyfinURLBuilder.validatedBaseURL(probe.url)
        XCTAssertThrowsError(try JellyfinURLBuilder.buildURL(baseURL: base, pathSegments: []))
        XCTAssertEqual(probe.requests.count, 0)
    }

    func testUnusableServerURLsAreRejected() async {
        let client = makeClient()
        for url in ["", "jf.test", "ftp://jf.test", "https://", "file:///etc"] {
            await assertThrows(JellyfinError.invalidURL, url) {
                try await client.send(Requests.PublicInfo(), baseURL: url)
            }
        }
    }

    func testCoverAndDownloadURLsEscapeTheItem() throws {
        let client = makeClient()
        try signIn(client, to: "https://jf.test/sub")
        XCTAssertEqual(
            client.coverImageURL(itemId: "a/b", maxWidth: 300)?.absoluteString,
            "https://jf.test/sub/Items/a%2Fb/Images/Primary?maxWidth=300&quality=90",
        )
        let download = try client.downloadURLRequest(for: "1")
        XCTAssertEqual(download.url?.absoluteString, "https://jf.test/sub/Items/1/Download")
        // Background sessions follow redirects unasked, and only drop the standard header for another origin.
        XCTAssertEqual(download.value(forHTTPHeaderField: "Authorization"), client.authHeader(token: "token-user-1"))
        XCTAssertNil(download.value(forHTTPHeaderField: "X-Emby-Token"))
        XCTAssertEqual(
            try client.downloadURLRequest(for: "a/b").url?.absoluteString,
            "https://jf.test/sub/Items/a%2Fb/Download",
        )
    }

    // MARK: - Answers

    func testStatusDecidesTheErrorWhateverTheBody() async {
        let probe = makeProbe()
        let client = makeClient()
        for status in [400, 401, 403, 404, 500, 503] {
            for body in ["", "<html>", "{}"] {
                probe.answer(.status(status, Data(body.utf8)))
                let expected = JellyfinError.httpError(statusCode: status, message: nil)
                await assertThrows(expected, "Decodable") {
                    try await client.send(Requests.UserViews(userId: "u"), baseURL: probe.url)
                }
                await assertThrows(expected, "Data") {
                    try await client.send(Requests.QuickConnectEnabled(), baseURL: probe.url)
                }
                await assertThrows(expected, "Empty") {
                    try await client.send(Requests.MarkUnplayed(userId: "u", itemId: "i"), baseURL: probe.url)
                }
            }
        }
    }

    func testEmptyAnswers() async throws {
        let probe = makeProbe()
        let client = makeClient()
        let favorite = Requests.SetFavorite(userId: "u", itemId: "i", isFavorite: true)
        for (status, body) in [(204, ""), (200, ""), (200, #"{"IsFavorite":true}"#)] {
            probe.answer(.status(status, Data(body.utf8)))
            let value = try await client.send(favorite, baseURL: probe.url)
            XCTAssertEqual(value, Empty.value)
        }
        probe.answer(.status(204))
        _ = try await client.send(StrictEmpty(), baseURL: probe.url)
        probe.answer(.status(200))
        await assertThrows(JellyfinError.decodingFailed) {
            try await client.send(StrictEmpty(), baseURL: probe.url)
        }
    }

    func testDataAnswersAreNotDecoded() async throws {
        let probe = makeProbe()
        let client = makeClient()
        for bytes in [Data("true".utf8), Data([0x00, 0xFF, 0xFE]), Data()] {
            probe.answer(.status(200, bytes))
            let value = try await client.send(Requests.QuickConnectEnabled(), baseURL: probe.url)
            XCTAssertEqual(value, bytes)
        }
    }

    func testAnswersAreDecodedOffTheMainThread() async throws {
        let probe = makeProbe()
        let value = try await makeClient().send(ThreadReporting(), baseURL: probe.url)
        XCTAssertFalse(value.decodedOnMainThread)
    }

    func testUnreadableAnswersFailToDecode() async {
        let probe = makeProbe()
        let client = makeClient()
        for body in ["", "<html></html>", "[1]"] {
            probe.answer(.status(200, Data(body.utf8)))
            await assertThrows(JellyfinError.decodingFailed, body) {
                try await client.send(Requests.UserViews(userId: "u"), baseURL: probe.url)
            }
        }
    }

    func testConnectionFailuresSurfaceAsURLErrors() async {
        let probe = makeProbe()
        let client = makeClient()
        for code in [URLError.Code.cannotConnectToHost, .timedOut, .notConnectedToInternet] {
            probe.answer(.failure(code))
            do {
                _ = try await client.send(Requests.PublicInfo(), baseURL: probe.url)
                XCTFail("no error")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, code, "\(error)")
            }
        }
    }
}

/// What the sign-in screen and `JellyfinClient` report when the device refuses to talk to a server.
@MainActor
final class JellyfinRefusedConnectionTests: TransportProbeTestCase {
    func testTheSignInScreenLearnsWhyAConnectionWasRefused() async {
        let probe = makeProbe()
        let provider = makeClient().loginProvider
        let expectations: [(URLError.Code, JellyfinAPIError)] = [
            (.appTransportSecurityRequiresSecureConnection, .insecureConnectionBlocked),
            (.serverCertificateUntrusted, .untrustedCertificate),
            (.secureConnectionFailed, .sslError),
        ]
        for (code, expected) in expectations {
            probe.answer(.failure(code))
            await assertThrows(expected) { try await provider.discoverServer(rawInput: probe.url) }
        }
    }

    func testRefusedConnectionsKeepTheirCauseAsURLErrors() {
        let expectations: [(JellyfinAPIError, URLError.Code)] = [
            (.insecureConnectionBlocked, .appTransportSecurityRequiresSecureConnection),
            (.untrustedCertificate, .serverCertificateUntrusted),
            (.sslError, .secureConnectionFailed),
            (.localNetworkDenied, .notConnectedToInternet),
            (.transportError(code: "x"), .cannotConnectToHost),
        ]
        for (error, code) in expectations {
            XCTAssertEqual((JellyfinClient.shioriError(for: error) as? URLError)?.code, code, "\(error)")
        }
    }
}

/// Which redirects are followed: only within the origin, except for the discovery of a server.
@MainActor
final class JellyfinTransportRedirectTests: TransportProbeTestCase {
    func testCrossOriginRedirectIsNotFollowed() async throws {
        let probe = makeProbe()
        let other = makeProbe()
        let client = makeClient()
        try signIn(client, to: probe.url)
        probe.answer(.redirect("\(other.url)/collect"))
        await assertThrows(JellyfinError.httpError(statusCode: 302, message: nil)) { try await client.fetchUserViews() }
        XCTAssertEqual(probe.requests.map { $0.header("X-Emby-Token") }, ["token-user-1"])
        XCTAssertEqual(other.requests.count, 0, "the token left the server")
        XCTAssertFalse(client.isAuthenticationExpired)
    }

    func testSameOriginRedirectIsFollowed() async throws {
        let probe = makeProbe()
        let client = makeClient()
        try signIn(client, to: probe.url)
        let auth = try JellyfinAuthenticatedContext(
            session: XCTUnwrap(client.session), token: "token-user-1", epoch: client.sessionEpoch,
        )
        probe.answer(.redirect("https://\(probe.host)/moved"))
        _ = try await client.fetchUserData(itemId: "i", auth: auth)
        XCTAssertEqual(probe.requests.map(\.url), ["\(probe.url)/Users/user-1/Items/i/UserData", "https://\(probe.host)/moved"])
    }

    // MARK: - Discovery

    func testDiscoveryFollowsAnUpgradeToHTTPSAndReturnsItsAddress() async throws {
        let probe = makeProbe()
        let client = makeClient()
        let plain = "http://\(probe.host)/jellyfin"
        let secure = "https://\(probe.host)"
        let endpoint = "/System/Info/Public"
        let cases = [
            (target: "\(secure)/jellyfin\(endpoint)", address: "\(secure)/jellyfin"),
            (target: "\(secure):8920/jellyfin\(endpoint)", address: "\(secure):8920/jellyfin"),
            (target: "\(secure)\(endpoint)", address: secure),
            // Where the server is cannot be told from this one.
            (target: "\(secure)/moved", address: plain),
        ]
        for (target, address) in cases {
            let count = probe.requests.count
            probe.answer(.redirect(target))
            let answer = try await client.fetchPublicInfo(serverURL: plain)
            XCTAssertEqual(answer.normalizedURL, address, target)
            XCTAssertEqual(probe.requests.dropFirst(count).map(\.url), [plain + endpoint, target])
        }
    }

    func testDiscoveryFollowsNoOtherRedirect() async {
        let probe = makeProbe()
        let other = makeProbe()
        let client = makeClient()
        let plain = "http://\(probe.host)/jellyfin"
        // Every hop but the last one is followed, so as many requests are sent as there are hops.
        let cases: [(server: String, hops: [String])] = [
            (plain, ["https://\(other.host)/jellyfin/System/Info/Public"]),
            (probe.url, ["\(other.url)/System/Info/Public"]),
            (probe.url, ["\(plain)/System/Info/Public"]),
            (plain, ["http://\(probe.host):8096/moved"]),
            (plain, ["\(probe.url)/moved", "\(plain)/back"]),
        ]
        for (server, hops) in cases {
            let count = probe.requests.count
            probe.answer(.redirect(hops[0], then: Array(hops.dropFirst())))
            await assertThrows(JellyfinError.httpError(statusCode: 302, message: nil), "\(server) → \(hops)") {
                try await client.fetchPublicInfo(serverURL: server)
            }
            XCTAssertEqual(probe.requests.count - count, hops.count, "\(server) → \(hops)")
        }
        XCTAssertEqual(other.requests.count, 0)
    }

    func testRequestsWithASecretAreNotUpgraded() async throws {
        let probe = makeProbe()
        let other = makeProbe()
        let client = makeClient()
        let plain = "http://\(probe.host)/jellyfin"
        try signIn(client, to: plain)
        func check(_ target: String, _ name: String, _ operation: () async throws -> some Any) async {
            let count = probe.requests.count
            probe.answer(.redirect(target))
            await assertThrows(JellyfinError.httpError(statusCode: 302, message: nil), name, operation)
            XCTAssertEqual(probe.requests.count - count, 1, name)
        }
        let upgrade = "\(probe.url)/moved"
        await check(upgrade, "token") { try await client.fetchUserViews() }
        await check("\(other.url)/collect", "token, other host") { try await client.fetchUserViews() }
        await check(upgrade, "discovery with a token") {
            try await client.send(JellyfinRequests.PublicInfo(), baseURL: plain, token: "token-user-1")
        }
        await check(upgrade, "Quick Connect secret in the query") {
            try await client.checkQuickConnect(serverURL: plain, secret: "s")
        }
        await check(upgrade, "Quick Connect secret in the body") {
            try await client.send(JellyfinRequests.AuthenticateWithQuickConnect(secret: "s"), baseURL: plain)
        }
        XCTAssertEqual(other.requests.count, 0, "the token left the server")
    }
}
