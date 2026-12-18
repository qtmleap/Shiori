import Foundation
import Get
import Observation
import UIKit

public enum JellyfinError: LocalizedError {
    case invalidURL
    case notAuthenticated
    case httpError(statusCode: Int, message: String?)
    case quickConnectDisabled
    case decodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return ShioriL10n.text("サーバーURLの形式が正しくありません（例: http://192.168.1.10:8096）。")
        case .notAuthenticated:
            return ShioriL10n.text("Jellyfin サーバーにログインしていません。")
        case .httpError(let code, let message):
            if let message, !message.isEmpty {
                return ShioriL10n.text("サーバーエラー (\(code)): \(message)")
            }
            return ShioriL10n.text("サーバーとの通信に失敗しました (HTTP \(code))。")
        case .quickConnectDisabled:
            return ShioriL10n.text("このサーバーではクイックコネクトが無効になっています。管理画面で有効にするか、ユーザー名・パスワードでログインしてください。")
        case .decodingFailed:
            return ShioriL10n.text("サーバー応答の解析に失敗しました。")
        }
    }
}

private final class JellyfinAPIDelegate: APIClientDelegate, @unchecked Sendable {
    let authHeader: String
    let token: String?

    init(authHeader: String, token: String?) {
        self.authHeader = authHeader
        self.token = token
    }

    func client(_ client: APIClient, willSendRequest request: inout URLRequest) async throws {
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
    }
}

/// Jellyfin API client powered by MIT-licensed `Get` (`APIClient` + `Request<T>`).
/// Supports Quick Connect, password login, book library browsing, downloads, and reading progress/favorite sync.
@Observable
@MainActor
public final class JellyfinClient {
    public static let sessionStorageKey = "shiori.jellyfin.session"
    public static let tokenKeychainKey = "shiori.jellyfin.accessToken"
    public static let deviceIdStorageKey = "shiori.jellyfin.deviceId"
    public static let progressTicksScale: Int64 = 10_000_000_000
    /// Minimum interval between automatic reading-progress pushes per item (see `scheduleReadingProgressSync`).
    public static let progressSyncInterval: TimeInterval = 30

    public private(set) var session: JellyfinServerSession?
    public private(set) var accessToken: String?

    @ObservationIgnored public let deviceId: String
    /// `APIClient` instances reused per (server URL, token) so each call does not build a new `URLSession`.
    @ObservationIgnored private var apiClientCache: [String: APIClient] = [:]
    /// Pre-computed `Authorization` header per token (device name lookup is not free).
    @ObservationIgnored private var authHeaderCache: [String: String] = [:]
    @ObservationIgnored private var pendingProgress: [String: PendingProgress] = [:]
    @ObservationIgnored private var lastProgressSentAt: [String: Date] = [:]
    @ObservationIgnored private var progressFlushTasks: [String: Task<Void, Never>] = [:]

    private struct PendingProgress {
        var currentPage: Int
        var totalPages: Int
        var isCompleted: Bool
    }

    public var isConnected: Bool {
        session != nil && accessToken != nil
    }

    public init() {
        if let saved = UserDefaults.standard.string(forKey: Self.deviceIdStorageKey) {
            self.deviceId = saved
        } else {
            let created = UUID().uuidString
            UserDefaults.standard.set(created, forKey: Self.deviceIdStorageKey)
            self.deviceId = created
        }
        restoreSession()
    }

    private func restoreSession() {
        guard let data = UserDefaults.standard.data(forKey: Self.sessionStorageKey),
              let savedSession = try? JSONDecoder().decode(JellyfinServerSession.self, from: data),
              let token = KeychainStore.load(forKey: Self.tokenKeychainKey),
              !token.isEmpty else {
            return
        }
        self.session = savedSession
        self.accessToken = token
    }

    public func saveSession(_ newSession: JellyfinServerSession, token: String) {
        apiClientCache.removeAll()
        self.session = newSession
        self.accessToken = token
        if let encoded = try? JSONEncoder().encode(newSession) {
            UserDefaults.standard.set(encoded, forKey: Self.sessionStorageKey)
        }
        KeychainStore.save(token, forKey: Self.tokenKeychainKey)
    }

    public func signOut() {
        apiClientCache.removeAll()
        authHeaderCache.removeAll()
        pendingProgress.removeAll()
        progressFlushTasks.values.forEach { $0.cancel() }
        progressFlushTasks.removeAll()
        self.session = nil
        self.accessToken = nil
        UserDefaults.standard.removeObject(forKey: Self.sessionStorageKey)
        KeychainStore.delete(forKey: Self.tokenKeychainKey)
    }

    // MARK: - URL & Auth Header Helpers

    public static func normalizeServerURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let url = URL(string: trimmed), url.host != nil else { return nil }
        return trimmed
    }

    public static func authorizationHeader(deviceId: String, deviceName: String? = nil, token: String? = nil) -> String {
        let resolvedDevice = deviceName ?? UIDevice.current.name
        let safeDevice = resolvedDevice.replacingOccurrences(of: "\"", with: "")
        var header = "MediaBrowser Client=\"Shiori\", Device=\"\(safeDevice)\", DeviceId=\"\(deviceId)\", Version=\"1.0.0\""
        if let token, !token.isEmpty {
            header += ", Token=\"\(token)\""
        }
        return header
    }

    private func authHeader(token: String?) -> String {
        let key = token ?? ""
        if let cached = authHeaderCache[key] { return cached }
        let header = Self.authorizationHeader(deviceId: deviceId, token: token)
        authHeaderCache[key] = header
        return header
    }

    /// Returns a cached `APIClient` for (baseURL, token); creates one (and its `URLSession`) only on first use.
    private func makeAPIClient(baseURL: String, token: String? = nil) throws -> APIClient {
        let cacheKey = "\(baseURL)\u{1F}\(token ?? "")"
        if let cached = apiClientCache[cacheKey] { return cached }
        guard let url = URL(string: baseURL) else {
            throw JellyfinError.invalidURL
        }
        let delegate = JellyfinAPIDelegate(authHeader: authHeader(token: token), token: token)
        let client = APIClient(baseURL: url) { config in
            config.delegate = delegate
            config.sessionConfiguration.timeoutIntervalForRequest = 20
        }
        if apiClientCache.count > 8 { apiClientCache.removeAll() }
        apiClientCache[cacheKey] = client
        return client
    }

    private func mapError(_ error: Error) -> Error {
        if let apiError = error as? APIError {
            switch apiError {
            case .unacceptableStatusCode(let code):
                return JellyfinError.httpError(statusCode: code, message: nil)
            }
        }
        return error
    }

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

    public func isQuickConnectEnabled(serverURL: String) async throws -> Bool {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let response = try await client.send(Request<Data>(path: "/QuickConnect/Enabled"))
            if let boolVal = try? JSONDecoder().decode(Bool.self, from: response.value) {
                return boolVal
            }
            let text = String(data: response.value, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return text == "true"
        } catch {
            return false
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
                query: [("secret", secret)]
            )
            return try await client.send(req).value
        } catch {
            throw mapError(error)
        }
    }

    public func authenticateWithQuickConnect(
        serverURL: String,
        serverInfo: JellyfinPublicInfo,
        secret: String
    ) async throws -> JellyfinServerSession {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let req = Request<JellyfinAuthResponse>(
                path: "/Users/AuthenticateWithQuickConnect",
                method: .post,
                body: ["Secret": secret]
            )
            let auth = try await client.send(req).value
            let newSession = JellyfinServerSession(
                serverURL: serverURL,
                serverName: serverInfo.serverName ?? "Jellyfin",
                serverId: auth.serverId ?? serverInfo.id ?? UUID().uuidString,
                userId: auth.user.id,
                username: auth.user.name,
                deviceId: deviceId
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
        password: String
    ) async throws -> JellyfinServerSession {
        let client = try makeAPIClient(baseURL: serverURL)
        do {
            let req = Request<JellyfinAuthResponse>(
                path: "/Users/AuthenticateByName",
                method: .post,
                body: ["Username": username, "Pw": password]
            )
            let auth = try await client.send(req).value
            let newSession = JellyfinServerSession(
                serverURL: serverURL,
                serverName: serverInfo.serverName ?? "Jellyfin",
                serverId: auth.serverId ?? serverInfo.id ?? UUID().uuidString,
                userId: auth.user.id,
                username: auth.user.name,
                deviceId: deviceId
            )
            saveSession(newSession, token: auth.accessToken)
            return newSession
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - Library Browsing

    public func fetchUserViews() async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        let client = try makeAPIClient(baseURL: session.serverURL, token: token)
        do {
            let response: JellyfinItemsResponse = try await client.send(Request(path: "/Users/\(session.userId)/Views")).value
            return response.items
        } catch {
            throw mapError(error)
        }
    }

    public func fetchItems(
        parentId: String? = nil,
        recursive: Bool = false,
        searchTerm: String? = nil,
        onlyBooks: Bool = false
    ) async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        let client = try makeAPIClient(baseURL: session.serverURL, token: token)

        var query: [(String, String?)] = [
            ("Fields", "Overview,Path,DateCreated,UserData,Tags,Genres,People,ParentId,ProductionYear,PremiereDate"),
            ("SortBy", "IsFolder,SortName"),
            ("SortOrder", "Ascending"),
            ("Recursive", recursive ? "true" : "false"),
            ("IncludeItemTypes", onlyBooks ? "Book" : "Book,Folder,BoxSet,CollectionFolder")
        ]
        if let parentId {
            query.append(("ParentId", parentId))
        }
        if let searchTerm, !searchTerm.trimmingCharacters(in: .whitespaces).isEmpty {
            query.append(("SearchTerm", searchTerm))
        }

        do {
            let req = Request<JellyfinItemsResponse>(
                path: "/Users/\(session.userId)/Items",
                method: .get,
                query: query
            )
            return try await client.send(req).value.items
        } catch {
            throw mapError(error)
        }
    }

    public func coverImageURL(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URL? {
        guard let session, let token = accessToken else { return nil }
        var components = URLComponents(string: "\(session.serverURL)/Items/\(itemId)/Images/Primary")
        var items = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90"),
            URLQueryItem(name: "api_key", value: token)
        ]
        if let tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        components?.queryItems = items
        return components?.url
    }

    public func downloadURLRequest(for itemId: String) throws -> URLRequest {
        guard let session, let token = accessToken else {
            throw JellyfinError.notAuthenticated
        }
        guard let url = URL(string: "\(session.serverURL)/Items/\(itemId)/Download") else {
            throw JellyfinError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(authHeader(token: token), forHTTPHeaderField: "Authorization")
        request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        return request
    }

    // MARK: - Reading Progress & Favorites Sync

    public func syncFavorite(itemId: String, isFavorite: Bool) async {
        guard let session, let token = accessToken,
              let client = try? makeAPIClient(baseURL: session.serverURL, token: token) else { return }
        let req = Request<Void>(
            path: "/Users/\(session.userId)/FavoriteItems/\(itemId)",
            method: isFavorite ? .post : .delete
        )
        _ = try? await client.send(req)
    }

    public func syncReadingProgress(itemId: String, currentPage: Int, totalPages: Int, isCompleted: Bool) async {
        guard let session, let token = accessToken,
              let client = try? makeAPIClient(baseURL: session.serverURL, token: token) else { return }

        let progressRatio: Double
        if isCompleted {
            progressRatio = 1.0
        } else if totalPages > 0 {
            progressRatio = min(max(Double(currentPage + 1) / Double(totalPages), 0.0), 1.0)
        } else {
            progressRatio = 0.0
        }
        let ticks = Int64(progressRatio * Double(Self.progressTicksScale))

        let update = JellyfinUserDataUpdate(
            playbackPositionTicks: ticks,
            played: isCompleted,
            isFavorite: nil
        )
        let userDataReq = Request<Void>(
            path: "/Users/\(session.userId)/Items/\(itemId)/UserData",
            method: .post,
            body: update
        )
        _ = try? await client.send(userDataReq)

        let playedReq = Request<Void>(
            path: "/Users/\(session.userId)/PlayedItems/\(itemId)",
            method: isCompleted ? .post : .delete
        )
        _ = try? await client.send(playedReq)
    }

    // MARK: - Throttled Progress Sync (reader page turns)

    /// Records the latest reading position for `itemId` and pushes it to the server at most once every
    /// `progressSyncInterval` seconds. Completion (`isCompleted == true`) is sent immediately.
    /// Call `flushPendingProgressSync()` when the reader closes or the app goes to background.
    public func scheduleReadingProgressSync(itemId: String, currentPage: Int, totalPages: Int, isCompleted: Bool) {
        guard isConnected else { return }
        pendingProgress[itemId] = PendingProgress(currentPage: currentPage, totalPages: totalPages, isCompleted: isCompleted)
        let now = Date()
        let last = lastProgressSentAt[itemId] ?? .distantPast
        let elapsed = now.timeIntervalSince(last)
        if isCompleted || elapsed >= Self.progressSyncInterval {
            sendPendingProgress(itemId: itemId)
            return
        }
        guard progressFlushTasks[itemId] == nil else { return }
        let wait = Self.progressSyncInterval - elapsed
        progressFlushTasks[itemId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.progressFlushTasks[itemId] = nil
            self.sendPendingProgress(itemId: itemId)
        }
    }

    /// Sends every pending throttled progress update immediately.
    public func flushPendingProgressSync() {
        for itemId in Array(pendingProgress.keys) {
            sendPendingProgress(itemId: itemId)
        }
    }

    private func sendPendingProgress(itemId: String) {
        progressFlushTasks.removeValue(forKey: itemId)?.cancel()
        guard let pending = pendingProgress.removeValue(forKey: itemId) else { return }
        lastProgressSentAt[itemId] = Date()
        Task {
            await self.syncReadingProgress(
                itemId: itemId,
                currentPage: pending.currentPage,
                totalPages: pending.totalPages,
                isCompleted: pending.isCompleted
            )
        }
    }

    public static func progressRatio(from userData: JellyfinUserData?) -> Double {
        guard let userData else { return 0 }
        if userData.played == true { return 1.0 }
        if let pct = userData.playedPercentage, pct > 0 {
            return min(max(pct / 100.0, 0), 1)
        }
        if let ticks = userData.playbackPositionTicks, ticks > 0 {
            return min(max(Double(ticks) / Double(progressTicksScale), 0), 1)
        }
        return 0
    }
}
