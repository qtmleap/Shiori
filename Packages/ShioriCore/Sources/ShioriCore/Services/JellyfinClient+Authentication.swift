import Foundation
import JellyfinSDK

extension JellyfinClient {
    // MARK: - Server Probe & Quick Connect

    /// `normalizedURL` is the `https` one when the server moved the discovery there, so that signing in goes there too.
    public func fetchPublicInfo(serverURL rawURL: String) async throws -> (normalizedURL: String, info: JellyfinPublicInfo) {
        guard let normalized = Self.normalizeServerURL(rawURL) else {
            throw JellyfinError.invalidURL
        }
        let request = JellyfinRequests.PublicInfo()
        let answer = try await sendReportingURL(request, baseURL: normalized)
        let upgraded = Self.upgradedServerURL(normalized, answeredBy: answer.url, path: request.pathSegments)
        return (upgraded ?? normalized, answer.value)
    }

    /// Throws when the server could not be asked, which says nothing about whether Quick Connect is enabled.
    public func isQuickConnectEnabled(serverURL: String) async throws -> Bool {
        do {
            let answer = try await send(JellyfinRequests.QuickConnectEnabled(), baseURL: serverURL)
            if let boolVal = try? JSONDecoder().decode(Bool.self, from: answer) {
                return boolVal
            }
            let text = String(data: answer, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return text == "true"
        } catch JellyfinError.httpError(statusCode: 404, _) {
            // Servers from before Quick Connect do not have the endpoint.
            return false
        }
    }

    public func initiateQuickConnect(serverURL: String) async throws -> QuickConnectResult {
        let enabled = try await isQuickConnectEnabled(serverURL: serverURL)
        guard enabled else {
            throw JellyfinError.quickConnectDisabled
        }
        return try await send(JellyfinRequests.InitiateQuickConnect(), baseURL: serverURL)
    }

    public func checkQuickConnect(serverURL: String, secret: String) async throws -> QuickConnectResult {
        try await send(JellyfinRequests.CheckQuickConnect(secret: secret), baseURL: serverURL)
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
        let request = JellyfinRequests.AuthenticateWithQuickConnect(secret: quickConnectSecret)
        let auth = try await send(request, baseURL: serverURL)
        let answer = ServerLoginAnswer(
            serverName: serverInfo.serverName,
            authServerId: auth.serverId,
            publicInfoId: serverInfo.id,
            userId: auth.user.id,
            username: auth.user.name,
            accessToken: auth.accessToken,
        )
        return makeSession(serverURL: serverURL, answer: answer)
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
}
