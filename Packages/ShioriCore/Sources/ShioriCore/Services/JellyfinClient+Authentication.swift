import Foundation
import Get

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

    public func authenticateWithQuickConnect(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        secret: String,
    ) async throws -> JellyfinServerSession {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let req = Request<JellyfinAuthResponse>(
                path: "/Users/AuthenticateWithQuickConnect",
                method: .post,
                body: ["Secret": secret],
            )
            let auth = try await client.send(req).value
            let newSession = JellyfinServerSession(
                serverURL: serverURL,
                serverName: serverInfo.serverName ?? "Jellyfin",
                serverId: Self.resolvedServerId(
                    authServerId: auth.serverId,
                    publicInfoId: serverInfo.id,
                    serverURL: serverURL,
                ),
                userId: auth.user.id,
                username: auth.user.name,
                deviceId: deviceId,
            )
            saveSession(newSession, token: auth.accessToken)
            return newSession
        } catch {
            throw mapError(error)
        }
    }

    public func authenticateByName(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        username: String,
        password: String,
    ) async throws -> JellyfinServerSession {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let req = Request<JellyfinAuthResponse>(
                path: "/Users/AuthenticateByName",
                method: .post,
                body: ["Username": username, "Pw": password],
            )
            let auth = try await client.send(req).value
            let newSession = JellyfinServerSession(
                serverURL: serverURL,
                serverName: serverInfo.serverName ?? "Jellyfin",
                serverId: Self.resolvedServerId(
                    authServerId: auth.serverId,
                    publicInfoId: serverInfo.id,
                    serverURL: serverURL,
                ),
                userId: auth.user.id,
                username: auth.user.name,
                deviceId: deviceId,
            )
            saveSession(newSession, token: auth.accessToken)
            return newSession
        } catch {
            throw mapError(error)
        }
    }
}
