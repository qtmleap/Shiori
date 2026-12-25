@testable import Shiori
import ShioriCore
import XCTest

/// Keeps the next scripted call suspended, cancelled or not, until the test releases it.
@MainActor
final class Gate {
    private var holdsNext = false
    private var continuation: CheckedContinuation<Void, Never>?

    var isHolding: Bool { continuation != nil }

    func holdNext() {
        holdsNext = true
    }

    func pass() async {
        guard holdsNext else { return }
        holdsNext = false
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

/// Answers the sign-in requests, so that the real `JellyfinClient` can run it offline.
private final class SignInStubProtocol: URLProtocol {
    override static func canInit(with _: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let json: [String: Any]
        if url.path.hasSuffix("/System/Info/Public") {
            json = ["ServerName": "Test", "Id": "server"]
        } else if url.path.contains("/Users/Authenticate"), let name = requestedName() {
            json = ["User": ["Id": "user-\(name)", "Name": name], "AccessToken": "token-\(name)", "ServerId": "server"]
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        guard let body = try? JSONSerialization.data(withJSONObject: json),
              let response = HTTPURLResponse(
                  url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"],
              )
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// `URLSession` hands a protocol the body as a stream.
    private func requestedName() -> String? {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(buffer, count: count)
            }
        }
        let fields = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        return fields?["Username"] ?? fields?["Secret"]
    }
}

/// Jellyfin scripted in memory: each Quick Connect start issues `secret1`, `secret2`… and a secret is approved by hand.
/// Signing in runs on a real `JellyfinClient`, so its session shows what was actually installed.
@MainActor
final class ScriptedServer: ServerConnecting {
    var approved: Set<String> = []
    /// While `true`, `initiateQuickConnect` does not answer (until it is set back to `false`).
    var holdsInitiation = false
    var passwordError: Error?
    let authentication = Gate()
    private(set) var issued = 0
    private(set) var initiations = 0
    private(set) var checks: [String] = []
    private(set) var authenticated: [String] = []
    /// User names of the sessions the screen asked to install.
    private(set) var installed: [String] = []
    let jellyfin: JellyfinClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInStubProtocol.self]
        return JellyfinClient(sessionConfiguration: configuration, restorePersistedSession: false)
    }()

    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func fetchPublicInfo(serverURL: String) async throws -> (normalizedURL: String, info: JellyfinPublicInfo) {
        try (XCTUnwrap(JellyfinClient.normalizeServerURL(serverURL)), decode(#"{"ServerName":"Test"}"#))
    }

    func initiateQuickConnect(serverURL _: String) async throws -> QuickConnectResult {
        initiations += 1
        while holdsInitiation {
            await Task.yield()
        }
        issued += 1
        return try decode(#"{"Secret":"secret\#(issued)","Code":"00000\#(issued)"}"#)
    }

    func checkQuickConnect(serverURL _: String, secret: String) async throws -> QuickConnectResult {
        checks.append(secret)
        return try decode(#"{"Secret":"\#(secret)","Code":"0","Authenticated":\#(approved.contains(secret))}"#)
    }

    func authenticate(
        serverURL: String, serverInfo: JellyfinPublicInfo, quickConnectSecret: String,
    ) async throws -> JellyfinSession {
        let session = try await jellyfin.authenticate(
            serverURL: serverURL, serverInfo: serverInfo, quickConnectSecret: quickConnectSecret,
        )
        await authentication.pass()
        authenticated.append(quickConnectSecret)
        return session
    }

    /// The answer can be held back after the server gave it, like a response that arrives late.
    func authenticate(serverURL: String, username: String, password: String) async throws -> JellyfinSession {
        let error = passwordError
        let session = try await jellyfin.authenticate(serverURL: serverURL, username: username, password: password)
        await authentication.pass()
        if let error { throw error }
        authenticated.append(username)
        return session
    }

    func installSession(_ session: JellyfinSession) {
        jellyfin.installSession(session)
        installed.append(jellyfin.session?.username ?? "")
    }
}

/// The clock seam: every poll interval is one `tick()` of the test, so no test waits for real time.
actor ManualClock {
    private var sleepers: [UUID: CheckedContinuation<Void, Error>] = [:]
    private(set) var requested: [Duration] = []

    var sleeping: Int { sleepers.count }

    func sleep(for duration: Duration) async throws {
        requested.append(duration)
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sleepers[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func tick() {
        let due = sleepers.values
        sleepers = [:]
        for sleeper in due {
            sleeper.resume()
        }
    }

    private func cancel(_ id: UUID) {
        sleepers.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

@MainActor
final class ConnectionHarness {
    let server = ScriptedServer()
    let clock = ManualClock()
    let librarySync = Gate()
    let model: ServerConnectionModel
    var syncOutcome: JellyfinSyncOutcome = .completed(JellyfinReconciliationSummary())
    private(set) var syncs = 0
    private(set) var syncFailures: [String] = []
    private(set) var completions = 0

    init() {
        let clock = clock
        model = ServerConnectionModel(sleep: { try await clock.sleep(for: $0) })
        model.serverURLInput = "media.example"
    }

    var services: ServerConnectionModel.Services {
        ServerConnectionModel.Services(
            client: server,
            syncLibrary: {
                self.syncs += 1
                await self.librarySync.pass()
                return self.syncOutcome
            },
            reportSyncFailure: { self.syncFailures.append($0) },
            finish: { self.completions += 1 },
        )
    }

    func connect() async {
        await model.connectWithQuickConnect(using: services)
    }

    /// Starts a sign-in that runs on into whichever gate the test closed.
    func signIn(
        _ method: ServerConnectionModel.AuthMethod, username: String = "reader",
    ) async throws -> Task<Void, Never> {
        model.authMethod = method
        if method == .password {
            model.username = username
            return Task { await self.model.loginWithPassword(using: self.services) }
        }
        await connect()
        try await pollIsWaiting()
        let poll = try XCTUnwrap(model.pollingTask)
        server.approved.insert("secret\(server.issued)")
        await clock.tick()
        return poll
    }

    /// Waits until exactly one poll is asleep on the clock (and none that should have been cancelled).
    func pollIsWaiting(file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while await clock.sleeping != 1 {
            guard ContinuousClock.now < deadline else {
                XCTFail("No poll is waiting", file: file, line: line)
                throw CancellationError()
            }
            await Task.yield()
        }
    }
}
