import Foundation
import Get
import JellyfinSDK

extension JellyfinClient {
    // MARK: - Server Probe & Quick Connect

    public func fetchPublicInfo(serverURL rawURL: String) async throws -> (normalizedURL: String, info: JellyfinPublicInfo) {
        guard let normalized = Self.normalizeServerURL(rawURL) else {
            throw JellyfinError.invalidURL
        }
        let client = try makeAPIClient(baseURL: normalized)
        do {
            let info: JellyfinPublicInfo = try await client.send(Request(path: "/System/Info/Public")).value
            return (normalized, info)
        } catch {
            throw mapError(error)
        }
    }

    /// Throws when the server could not be asked, which says nothing about whether Quick Connect is enabled.
    public func isQuickConnectEnabled(serverURL: String) async throws -> Bool {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let response = try await client.send(Request<Data>(path: "/QuickConnect/Enabled"))
            if let boolVal = try? JSONDecoder().decode(Bool.self, from: response.value) {
                return boolVal
            }
            let text = String(data: response.value, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return text == "true"
        } catch {
            let mapped = mapError(error)
            // Servers from before Quick Connect do not have the endpoint.
            if case JellyfinError.httpError(statusCode: 404, _) = mapped { return false }
            throw mapped
        }
    }

    public func initiateQuickConnect(serverURL: String) async throws -> QuickConnectResult {
        let enabled = try await isQuickConnectEnabled(serverURL: serverURL)
        guard enabled else {
            throw JellyfinError.quickConnectDisabled
        }
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let req = Request<QuickConnectResult>(path: "/QuickConnect/Initiate", method: .post)
            return try await client.send(req).value
        } catch {
            throw mapError(error)
        }
    }

    public func checkQuickConnect(serverURL: String, secret: String) async throws -> QuickConnectResult {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let req = Request<QuickConnectResult>(
                path: "/QuickConnect/Connect",
                method: .get,
                query: [("secret", secret)],
            )
            return try await client.send(req).value
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - Signing In

    /// Signs in with an approved Quick Connect code. Leaves the current login alone when the calling task was cancelled
    /// meanwhile.
    public func authenticateWithQuickConnect(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        secret: String,
    ) async throws -> JellyfinServerSession {
        try await installUnlessCancelled(
            authenticate(serverURL: serverURL, serverInfo: serverInfo, quickConnectSecret: secret),
        )
    }

    /// Signs in with a password. Leaves the current login alone when the calling task was cancelled meanwhile.
    public func authenticateByName(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        username: String,
        password: String,
    ) async throws -> JellyfinServerSession {
        try await installUnlessCancelled(
            authenticate(serverURL: serverURL, serverInfo: serverInfo, username: username, password: password),
        )
    }

    /// Asks the server for its identity and signs in. Leaves the current login alone when the calling task was cancelled
    /// meanwhile.
    @discardableResult
    public func signIn(serverURL: String, username: String, password: String) async throws -> JellyfinServerSession {
        try await installUnlessCancelled(authenticate(serverURL: serverURL, username: username, password: password))
    }

    /// Checks the password with the server without signing in: nothing is stored or active before `installSession(_:)`.
    public func authenticate(serverURL: String, username: String, password: String) async throws -> JellyfinSession {
        let (normalized, info) = try await fetchPublicInfo(serverURL: serverURL)
        return try await authenticate(serverURL: normalized, serverInfo: info, username: username, password: password)
    }

    /// Exchanges an approved Quick Connect secret without signing in: nothing is stored or active before
    /// `installSession(_:)`.
    public func authenticate(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        quickConnectSecret: String,
    ) async throws -> JellyfinSession {
        try await requestLogin(
            path: "/Users/AuthenticateWithQuickConnect",
            body: ["Secret": quickConnectSecret],
            serverURL: serverURL,
            serverInfo: serverInfo,
        )
    }

    /// Makes an authenticated login the active one. Synchronous, so a caller can check right before it that the login is
    /// still wanted. Throws as `saveSession` does, without activating the login.
    public func installSession(_ session: JellyfinSession) throws {
        try saveSession(session.serverSession, token: session.accessToken)
    }

    private func installUnlessCancelled(_ session: JellyfinSession) throws -> JellyfinServerSession {
        try Task.checkCancellation()
        try installSession(session)
        return session.serverSession
    }

    private func authenticate(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        username: String,
        password: String,
    ) async throws -> JellyfinSession {
        guard let url = URL(string: serverURL), url.host != nil else { throw JellyfinError.invalidURL }
        do {
            let login = try await loginProvider.authenticate(
                serverURL: url,
                serverInfo: nil,
                username: username,
                password: password,
            )
            let answer = ServerLoginAnswer(
                serverName: serverInfo.serverName,
                authServerId: login.account.serverId,
                publicInfoId: serverInfo.id,
                userId: login.account.userId,
                username: login.account.username,
                accessToken: login.accessToken,
            )
            return makeSession(serverURL: serverURL, answer: answer)
        } catch {
            throw Self.shioriError(for: error)
        }
    }

    private func requestLogin(
        path: String,
        body: [String: String],
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
    ) async throws -> JellyfinSession {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let auth = try await client.send(Request<JellyfinAuthResponse>(path: path, method: .post, body: body)).value
            let answer = ServerLoginAnswer(
                serverName: serverInfo.serverName,
                authServerId: auth.serverId,
                publicInfoId: serverInfo.id,
                userId: auth.user.id,
                username: auth.user.name,
                accessToken: auth.accessToken,
            )
            return makeSession(serverURL: serverURL, answer: answer)
        } catch {
            throw mapError(error)
        }
    }
}
