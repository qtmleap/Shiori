import Nuke
import os
@testable import ShioriCore
import UIKit
import XCTest

/// P1-4: covers are requested without credentials in the URL and never cross from one account to another.
@MainActor
final class CoverAuthenticationTests: XCTestCase {
    private let client = JellyfinClient(restorePersistedSession: false)
    private var cache: CoverImageCache!
    private var cacheName = ""

    override func setUp() async throws {
        CoverProtocol.reset()
        cacheName = "cover-tests-\(UUID().uuidString)"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoverProtocol.self]
        cache = CoverImageCache(name: cacheName, sessionConfiguration: configuration)
        signIn("alice")
    }

    override func tearDown() async throws {
        CoverProtocol.reset()
        cache.clearAll()
        cache.flushDiskCache()
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent(cacheName))
        }
    }

    private func signIn(_ user: String) {
        XCTAssertNoThrow(try client.saveSession(JellyfinServerSession(
            serverURL: "https://jf.test/sub", serverName: "", serverId: "srv-1", userId: user, username: user, deviceId: "d",
        ), token: "token-\(user)"))
    }

    private func load(_ bookId: String = "book", itemId: String = "1") async -> UIImage? {
        await cache.loadCover(
            bookId: bookId,
            imageTag: "tag",
            localFileURL: nil,
            remoteRequest: client.coverImageURLRequest(itemId: itemId, tag: "tag"),
        )
    }

    func testCoverURLHasNoCredentialsAndTheRequestHasThemInHeaders() throws {
        let url = try XCTUnwrap(client.coverImageURL(itemId: "1", tag: "a b", maxWidth: 300))
        XCTAssertEqual(url.absoluteString, "https://jf.test/sub/Items/1/Images/Primary?maxWidth=300&quality=90&tag=a%20b")
        let request = try XCTUnwrap(client.coverImageURLRequest(itemId: "1", tag: "a b", maxWidth: 300))
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "token-alice")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"token-alice\""), true)
        client.signOut()
        XCTAssertNil(client.coverImageURL(itemId: "1"))
        XCTAssertNil(client.coverImageURLRequest(itemId: "1"))
    }

    func testCoverIsLoadedWithHeadersAndCached() async throws {
        let first = await load()
        XCTAssertNotNil(first)
        let request = try XCTUnwrap(CoverProtocol.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "token-alice")
        XCTAssertFalse(try XCTUnwrap(request.url?.absoluteString).contains("token"))
        let second = await load()
        XCTAssertTrue(second === first)
        XCTAssertEqual(CoverProtocol.requests.count, 1)
    }

    func testPipelineIsReplacedAndNeverSharesRequestsByURL() async throws {
        let before = cache.pipeline
        XCTAssertFalse(before.configuration.isTaskCoalescingEnabled)
        let loader = try XCTUnwrap(before.configuration.dataLoader as? DataLoader)
        XCTAssertNil(loader.session.configuration.urlCache)
        XCTAssertTrue(loader.delegate is SameOriginAuthRedirectDelegate)
        _ = await load()

        cache.resetForSessionChange()

        XCTAssertFalse(cache.pipeline === before)
        XCTAssertFalse(cache.pipeline.configuration.isTaskCoalescingEnabled)
        XCTAssertNil(cache.cachedImage(bookId: "book", imageTag: "tag"))
        CoverProtocol.answer = .status(404)
        let afterReset = await load()
        XCTAssertNil(afterReset, "the disk cache still held the previous account's cover")

        // One URL for two books: both ask the server.
        CoverProtocol.reset()
        async let one = load("one")
        async let two = load("two")
        let images = await [one, two]
        XCTAssertTrue(images.allSatisfy { $0 != nil })
        XCTAssertEqual(CoverProtocol.requests.count, 2)
    }

    func testCoverRequestedBeforeAnAccountSwitchIsNotDelivered() async {
        let gate = FirstCallGate()
        cache.didResolveCover = { _ in await gate.pass() }
        let stale = Task { await load() }
        await fulfillment(of: [gate.reached], timeout: 60)
        signIn("bob")
        cache.resetForSessionChange()
        gate.release()
        let delivered = await stale.value
        XCTAssertNil(delivered)
        XCTAssertNil(cache.cachedImage(bookId: "book", imageTag: "tag"))
        let fresh = await load()
        XCTAssertNotNil(fresh)
        XCTAssertEqual(CoverProtocol.requests.last?.value(forHTTPHeaderField: "X-Emby-Token"), "token-bob")
    }

    func testMemoryWarningKeepsTheDiskCopy() async throws {
        let image = try XCTUnwrap(UIImage(data: DownloadFixtures.png(.red)))
        let key = CoverImageCache.cacheKey(bookId: "book", imageTag: "tag")
        await cache.storeOnDisk(image, forKey: key, generation: cache.generation).value
        CoverProtocol.answer = .status(404)
        let fromDisk = await load()
        XCTAssertNotNil(fromDisk)
        XCTAssertNotNil(cache.cachedImage(forKey: key))

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(cache.cachedImage(forKey: key))
        let again = await load()
        XCTAssertNotNil(again)
    }

    // MARK: Redirects

    func testCredentialsStayOnTheirOrigin() async {
        CoverProtocol.answer = .redirect("https://jf.test/elsewhere.png")
        let sameOrigin = await load("same")
        XCTAssertNotNil(sameOrigin)
        XCTAssertEqual(CoverProtocol.requests.map(\.url?.host), ["jf.test", "jf.test"])

        CoverProtocol.reset()
        CoverProtocol.answer = .redirect("https://evil.test/collect.png")
        let otherOrigin = await load("other")
        XCTAssertNil(otherOrigin)
        XCTAssertEqual(CoverProtocol.requests.map(\.url?.host), ["jf.test"], "the redirect was followed")
    }

    func testRedirectPolicy() throws {
        func redirect(_ from: String, _ to: String, header: String?) throws -> Bool {
            var original = try URLRequest(url: XCTUnwrap(URL(string: from)))
            if let header {
                original.setValue("secret", forHTTPHeaderField: header)
            }
            return try SameOriginPolicy.redirect(of: original, to: URLRequest(url: XCTUnwrap(URL(string: to)))) != nil
        }
        for header in ["Authorization", "X-Emby-Token"] {
            XCTAssertTrue(try redirect("https://a/1", "https://A:443/2", header: header))
            for target in ["https://b/1", "http://a/1", "https://a:444/1"] {
                XCTAssertFalse(try redirect("https://a/1", target, header: header), "\(header) → \(target)")
            }
        }
        XCTAssertTrue(try redirect("https://a/1", "https://b/1", header: nil), "nothing to protect")
    }
}

/// Serves one PNG for every URL.
private final class CoverProtocol: URLProtocol {
    enum Answer: Sendable {
        case image
        case status(Int)
        /// Once; the target is served as an image.
        case redirect(String)
    }

    private struct State {
        var answer = Answer.image
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let png = DownloadFixtures.png(.red)

    static var answer: Answer {
        get { state.withLock { $0.answer } }
        set { state.withLock { $0.answer = newValue } }
    }

    static var requests: [URLRequest] {
        state.withLock { $0.requests }
    }

    static func reset() {
        state.withLock { $0 = State() }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func stopLoading() {}

    override func startLoading() {
        let request = request
        let answer = Self.state.withLock { state in
            state.requests.append(request)
            defer {
                if case .redirect = state.answer {
                    state.answer = .image
                }
            }
            return state.answer
        }
        guard let url = request.url else { return }
        func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) ?? .init()
        }
        switch answer {
            case .image:
                client?.urlProtocol(self, didReceive: response(200, ["Content-Type": "image/png"]), cacheStoragePolicy: .allowed)
                client?.urlProtocol(self, didLoad: Self.png)
            case let .status(status):
                client?.urlProtocol(self, didReceive: response(status), cacheStoragePolicy: .notAllowed)
            case let .redirect(target):
                guard let targetURL = URL(string: target) else { return }
                var next = request
                next.url = targetURL
                let redirect = response(302, ["Location": target])
                client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
                // What the server sent along with the redirect, in case it is not followed.
                client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
