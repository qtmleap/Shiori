import Foundation
import os
@testable import ShioriCore
import XCTest

/// Records what reaches the network and answers it. Every instance has its own host, so tests never share state.
final class TransportProbe: Sendable {
    enum Answer: Sendable {
        case status(Int, Data = Data())
        /// Once, followed by one redirect to each of `then`; after those the answer is 200 and `{}`.
        case redirect(String, then: [String] = [])
        case failure(URLError.Code)
    }

    struct Recorded: Sendable {
        let method: String?
        let url: String?
        let headers: [String: String]
        /// `nil` when there was neither a body nor a stream with content.
        let body: Data?

        func header(_ name: String) -> String? {
            headers.first { $0.key.lowercased() == name.lowercased() }?.value
        }
    }

    private struct State {
        var answer = Answer.status(200, Data("{}".utf8))
        var requests: [Recorded] = []
        var stopped = 0
        var isHolding = false
        var held: [@Sendable () -> Void] = []
    }

    private static let probes = OSAllocatedUnfairLock(initialState: [String: TransportProbe]())

    let host = "probe-\(UUID().uuidString.lowercased()).test"
    private let state = OSAllocatedUnfairLock(initialState: State())

    var url: String {
        "https://\(host)/jellyfin"
    }

    var requests: [Recorded] {
        state.withLock { $0.requests }
    }

    /// Loads that `URLSession` ended, whether finished or cancelled.
    var stopped: Int {
        state.withLock { $0.stopped }
    }

    init() {
        Self.probes.withLock { $0[host] = self }
    }

    func remove() {
        Self.probes.withLock { $0[host] = nil }
    }

    func answer(_ answer: Answer) {
        state.withLock { $0.answer = answer }
    }

    /// Withholds every answer until `release()`.
    func hold() {
        state.withLock { $0.isHolding = true }
    }

    func release() {
        let held = state.withLock { state in
            defer { (state.held, state.isHolding) = ([], false) }
            return state.held
        }
        held.forEach { $0() }
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TransportProbeProtocol.self]
        return configuration
    }

    fileprivate static func probe(for request: URLRequest) -> TransportProbe? {
        guard let host = request.url?.host else { return nil }
        return probes.withLock { $0[host] }
    }

    fileprivate func handle(_ request: URLRequest, respond: @escaping @Sendable (Answer) -> Void) {
        let body = MockJellyfinServer.body(of: request)
        let recorded = Recorded(
            method: request.httpMethod,
            url: request.url?.absoluteString,
            headers: request.allHTTPHeaderFields ?? [:],
            body: body?.isEmpty == false ? body : nil,
        )
        let answer: Answer? = state.withLock { state in
            state.requests.append(recorded)
            let answer = state.answer
            if case let .redirect(_, then) = answer {
                state.answer = then.first.map { .redirect($0, then: Array(then.dropFirst())) }
                    ?? .status(200, Data("{}".utf8))
            }
            guard state.isHolding else { return answer }
            state.held.append { respond(answer) }
            return nil
        }
        if let answer {
            respond(answer)
        }
    }

    fileprivate func noteStopped() {
        state.withLock { $0.stopped += 1 }
    }
}

private final class TransportProbeProtocol: URLProtocol {
    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func stopLoading() {
        TransportProbe.probe(for: request)?.noteStopped()
    }

    override func startLoading() {
        guard let probe = TransportProbe.probe(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        // `URLProtocol` is not `Sendable`, but each instance is answered exactly once.
        nonisolated(unsafe) let loader = self
        probe.handle(request) { loader.answer($0) }
    }

    private func answer(_ answer: TransportProbe.Answer) {
        guard let url = request.url else { return }
        func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) ?? .init()
        }
        switch answer {
            case let .status(status, data):
                client?.urlProtocol(self, didReceive: response(status), cacheStoragePolicy: .notAllowed)
                if !data.isEmpty {
                    client?.urlProtocol(self, didLoad: data)
                }
            case let .redirect(target, _):
                guard let targetURL = URL(string: target) else { return }
                var next = request
                next.url = targetURL
                let redirect = response(302, ["Location": target])
                client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
                // What the server sent along with the redirect, in case it is not followed.
                client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            case let .failure(code):
                client?.urlProtocol(self, didFailWithError: URLError(code))
                return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
class TransportProbeTestCase: XCTestCase {
    func makeProbe() -> TransportProbe {
        let probe = TransportProbe()
        addTeardownBlock { probe.remove() }
        return probe
    }

    func makeClient() -> JellyfinClient {
        JellyfinClient(sessionConfiguration: TransportProbe.sessionConfiguration(), restorePersistedSession: false)
    }

    @discardableResult
    func signIn(
        _ client: JellyfinClient,
        to serverURL: String,
        userId: String = "user-1",
    ) throws -> JellyfinAuthenticatedContext {
        let session = JellyfinServerSession(
            serverURL: serverURL,
            serverName: "Probe",
            serverId: "srv-1",
            userId: userId,
            username: userId,
            deviceId: client.deviceId,
        )
        try client.saveSession(session, token: "token-\(userId)")
        return JellyfinAuthenticatedContext(session: session, token: "token-\(userId)", epoch: client.sessionEpoch)
    }

    /// `JellyfinError` is not `Equatable`; its description names the case and every associated value.
    func assertThrows(
        _ expected: any Error,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> some Any,
    ) async {
        do {
            let value = try await operation()
            XCTFail("no error but \(value) \(message)", file: file, line: line)
        } catch {
            XCTAssertEqual(String(reflecting: error), String(reflecting: expected), message, file: file, line: line)
        }
    }
}
