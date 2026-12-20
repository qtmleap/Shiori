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
            case let .httpError(code, message):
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
    @ObservationIgnored var pendingProgress: [String: PendingProgress] = [:]
    @ObservationIgnored var lastProgressSentAt: [String: Date] = [:]
    @ObservationIgnored var progressFlushTasks: [String: Task<Void, Never>] = [:]

    struct PendingProgress {
        var currentPage: Int
        var totalPages: Int
        var isCompleted: Bool
    }

    public var isConnected: Bool {
        session != nil && accessToken != nil
    }

    public init() {
        if let saved = UserDefaults.standard.string(forKey: Self.deviceIdStorageKey) {
            deviceId = saved
        } else {
            let created = UUID().uuidString
            UserDefaults.standard.set(created, forKey: Self.deviceIdStorageKey)
            deviceId = created
        }
        restoreSession()
    }

    private func restoreSession() {
        guard let data = UserDefaults.standard.data(forKey: Self.sessionStorageKey),
              let savedSession = try? JSONDecoder().decode(JellyfinServerSession.self, from: data),
              let token = KeychainStore.load(forKey: Self.tokenKeychainKey),
              !token.isEmpty
        else {
            return
        }
        session = savedSession
        accessToken = token
    }

    public func saveSession(_ newSession: JellyfinServerSession, token: String) {
        apiClientCache.removeAll()
        session = newSession
        accessToken = token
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
        session = nil
        accessToken = nil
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

    func authHeader(token: String?) -> String {
        let key = token ?? ""
        if let cached = authHeaderCache[key] { return cached }
        let header = Self.authorizationHeader(deviceId: deviceId, token: token)
        authHeaderCache[key] = header
        return header
    }

    /// Returns a cached `APIClient` for (baseURL, token); creates one (and its `URLSession`) only on first use.
    func makeAPIClient(baseURL: String, token: String? = nil) throws -> APIClient {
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

    func mapError(_ error: Error) -> Error {
        if let apiError = error as? APIError {
            switch apiError {
                case let .unacceptableStatusCode(code):
                    return JellyfinError.httpError(statusCode: code, message: nil)
            }
        }
        return error
    }
}
