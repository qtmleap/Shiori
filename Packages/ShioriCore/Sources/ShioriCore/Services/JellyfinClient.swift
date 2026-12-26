import Foundation
import Get
import JellyfinSDK
import Observation
import UIKit

public enum JellyfinError: LocalizedError {
    case invalidURL
    case notAuthenticated
    case httpError(statusCode: Int, message: String?)
    case quickConnectDisabled
    case decodingFailed
    case credentialsNotErased

    public var errorDescription: String? {
        switch self {
            case .invalidURL:
                return ShioriL10n.text("サーバーURLの形式が正しくありません（例: https://jellyfin.example.com）。")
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
            case .credentialsNotErased:
                return ShioriL10n.text("ログイン情報を削除できませんでした。")
        }
    }
}

extension JellyfinError {
    /// The server answered, but does not accept the login (any more). HTTP 403 is no such answer: the server knows who is
    /// asking and only refuses this one item or action.
    static func isAuthenticationRefusal(_ error: any Error) -> Bool {
        guard case let JellyfinError.httpError(statusCode, _) = error else { return false }
        return statusCode == 401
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
            request.setValue(token, forHTTPHeaderField: JellyfinClient.accessTokenHeader)
        }
    }
}

/// Access token storage used by `JellyfinClient` (replaceable in tests).
public protocol JellyfinCredentialStoring: Sendable {
    /// Returns `false` when the value was not stored; an older value may then still be present.
    func save(_ value: String, forKey key: String) -> Bool
    func load(forKey key: String) -> String?
    @discardableResult
    func delete(forKey key: String) -> Bool
    /// Deletes the value and confirms that it is gone. Throws whenever that is not certain.
    func erase(forKey key: String) throws
}

public struct KeychainCredentialStore: JellyfinCredentialStoring {
    public init() {}

    public func save(_ value: String, forKey key: String) -> Bool { KeychainStore.save(value, forKey: key) }
    public func load(forKey key: String) -> String? { KeychainStore.load(forKey: key) }
    public func delete(forKey key: String) -> Bool { KeychainStore.delete(forKey: key) }
    public func erase(forKey key: String) throws { try KeychainStore.erase(forKey: key) }
}

/// Jellyfin API client powered by MIT-licensed `Get` (`APIClient` + `Request<T>`).
/// Supports Quick Connect, password login, book library browsing, downloads, and reading progress/favorite sync.
@Observable
@MainActor
public final class JellyfinClient {
    public static let sessionStorageKey = "shiori.jellyfin.session"
    public static let tokenKeychainKey = "shiori.jellyfin.accessToken"
    public static let deviceIdStorageKey = "shiori.jellyfin.deviceId"
    nonisolated static let accessTokenHeader = "X-Emby-Token"
    public static let progressTicksScale: Int64 = ReadingProgressMath.epubDefaultRunTimeTicks
    /// Minimum interval between automatic reading-progress pushes per book.
    public static let progressSyncInterval: TimeInterval = 30

    public private(set) var session: JellyfinServerSession?
    public private(set) var accessToken: String?
    /// `true` once the server refused the current login (HTTP 401), until a request succeeds or the user signs in
    /// again or out.
    public private(set) var isAuthenticationExpired: Bool = false
    /// Incremented whenever the session or token changes, so requests built for an earlier login are recognizable
    /// even after switching back to the same account.
    @ObservationIgnored public private(set) var sessionEpoch: Int64 = 0

    @ObservationIgnored public let deviceId: String
    @ObservationIgnored let sessionConfiguration: URLSessionConfiguration?
    /// See `loginProvider`.
    @ObservationIgnored var cachedLoginProvider: (any JellyfinAuthProvider)?
    /// `false` = never touch `UserDefaults` / Keychain (tests).
    @ObservationIgnored private let persistsSession: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let credentialStore: any JellyfinCredentialStoring
    /// `APIClient` instances reused per (server URL, token) so each call does not build a new `URLSession`.
    @ObservationIgnored private var apiClientCache: [String: APIClient] = [:]
    /// Pre-computed `Authorization` header per token (device name lookup is not free).
    @ObservationIgnored private var authHeaderCache: [String: String] = [:]

    /// Last queued mutation per `serverId␟userId␟itemId` (see `enqueueBookMutation`). Never cleared on session changes:
    /// an old account's in-flight request must still finish before a newer one for the same item starts.
    @ObservationIgnored var mutationTails: [String: MutationTailEntry] = [:]

    /// Called in registration order (see `addSessionChangeObserver`).
    @ObservationIgnored private var sessionChangeObservers: [(id: UUID, notify: @MainActor () -> Void)] = []

    struct MutationTailEntry {
        let id: UUID
        let task: Task<Void, Never>
    }

    public var isConnected: Bool {
        session != nil && accessToken != nil
    }

    /// - Parameters:
    ///   - sessionConfiguration: Source of `protocolClasses` and the request timeout for API calls (tests).
    ///   - restorePersistedSession: Restores the saved login on launch.
    ///   - persistSession: Whether logins and the device ID are stored; defaults to `restorePersistedSession`.
    ///   - defaults: Storage for the session metadata and device ID.
    ///   - credentialStore: Storage for the access token (Keychain in production).
    public init(
        sessionConfiguration: URLSessionConfiguration? = nil,
        restorePersistedSession: Bool = true,
        persistSession: Bool? = nil,
        defaults: UserDefaults = .standard,
        credentialStore: any JellyfinCredentialStoring = KeychainCredentialStore(),
    ) {
        self.defaults = defaults
        self.credentialStore = credentialStore
        self.sessionConfiguration = sessionConfiguration
        persistsSession = persistSession ?? restorePersistedSession
        guard persistsSession else {
            deviceId = UUID().uuidString
            return
        }
        if let saved = defaults.string(forKey: Self.deviceIdStorageKey) {
            deviceId = saved
        } else {
            let created = UUID().uuidString
            defaults.set(created, forKey: Self.deviceIdStorageKey)
            deviceId = created
        }
        if restorePersistedSession { restoreSession() }
    }

    private func restoreSession() {
        guard let data = defaults.data(forKey: Self.sessionStorageKey),
              let savedSession = try? JSONDecoder().decode(JellyfinServerSession.self, from: data),
              let token = credentialStore.load(forKey: Self.tokenKeychainKey),
              !token.isEmpty
        else {
            return
        }
        session = savedSession
        accessToken = token
    }

    /// Stores the login and makes it the active one.
    /// - Throws: `JellyfinStorageError.credentialsNotSaved` when it could not be stored. The login it was to replace then
    ///   stays active if its token can still be read back; otherwise the client signs out.
    public func saveSession(_ newSession: JellyfinServerSession, token: String) throws {
        try persist(newSession, token: token)
        if session != newSession || accessToken != token {
            sessionEpoch += 1
        }
        apiClientCache.removeAll()
        session = newSession
        accessToken = token
        isAuthenticationExpired = false
        notifySessionChangeObservers()
    }

    private func persist(_ newSession: JellyfinServerSession, token: String) throws {
        guard persistsSession else { return }
        let previousMetadata = defaults.data(forKey: Self.sessionStorageKey)
        let previousToken = credentialStore.load(forKey: Self.tokenKeychainKey)
        // The metadata acts as the commit marker: it only exists alongside the token it was saved with, so an
        // interrupted write restores as signed out instead of pairing one account with another's token.
        defaults.removeObject(forKey: Self.sessionStorageKey)
        if let encoded = try? JSONEncoder().encode(newSession),
           credentialStore.save(token, forKey: Self.tokenKeychainKey)
        {
            defaults.set(encoded, forKey: Self.sessionStorageKey)
            return
        }
        // A failed write leaves the older token in place, so the previous login can be committed again. When that token
        // cannot be read back, no login is left that would survive a relaunch, so none stays active either.
        if let previousMetadata, let previousToken,
           credentialStore.load(forKey: Self.tokenKeychainKey) == previousToken
        {
            defaults.set(previousMetadata, forKey: Self.sessionStorageKey)
        } else if isConnected {
            signOut()
        } else {
            credentialStore.delete(forKey: Self.tokenKeychainKey)
        }
        throw JellyfinStorageError.credentialsNotSaved
    }

    public func signOut() {
        apiClientCache.removeAll()
        authHeaderCache.removeAll()
        session = nil
        accessToken = nil
        isAuthenticationExpired = false
        sessionEpoch += 1
        if persistsSession {
            defaults.removeObject(forKey: Self.sessionStorageKey)
            credentialStore.delete(forKey: Self.tokenKeychainKey)
        }
        notifySessionChangeObservers()
    }

    /// Signs out and confirms that no credential is left in storage.
    func signOutErasingCredentials() throws {
        signOut()
        try eraseStoredCredentials()
    }

    /// Removes the stored login without touching the active session, and confirms that nothing is left of it.
    func eraseStoredCredentials() throws {
        guard persistsSession else { return }
        defaults.removeObject(forKey: Self.sessionStorageKey)
        do {
            try credentialStore.erase(forKey: Self.tokenKeychainKey)
        } catch {
            // The Keychain's own messages are not meant for users.
            throw JellyfinError.credentialsNotErased
        }
        guard defaults.object(forKey: Self.sessionStorageKey) == nil else { throw JellyfinError.credentialsNotErased }
    }

    // MARK: - Expired Logins

    /// Call when the server refused a request of the *current* login. Does nothing while signed out.
    public func markAuthenticationExpired() {
        guard isConnected, !isAuthenticationExpired else { return }
        isAuthenticationExpired = true
    }

    /// Call when a request sent with `token` outside of `authenticatedFetch` (a file download) was answered with HTTP 401.
    /// Says nothing about the current login when that has another token.
    func noteAuthenticationRefusal(ofToken token: String) {
        if token == accessToken { markAuthenticationExpired() }
    }

    /// Every authenticated API request goes through here, whether for the library, reading progress or the outbox. Maps
    /// its error and records whether the server still accepts the login. An answer that arrives after the login changed says
    /// nothing about the new one.
    func authenticatedFetch<T>(_ request: () async throws -> T) async throws -> T {
        let epoch = sessionEpoch
        do {
            let value = try await request()
            if epoch == sessionEpoch, isAuthenticationExpired { isAuthenticationExpired = false }
            return value
        } catch {
            let mapped = mapError(error)
            if epoch == sessionEpoch, JellyfinError.isAuthenticationRefusal(mapped) { markAuthenticationExpired() }
            throw mapped
        }
    }

    // MARK: - Session Observers

    /// Calls `observer` synchronously at the end of every `saveSession` and `signOut`, before control returns to the
    /// caller, so nothing can act on the new session with the previous account's data.
    @discardableResult
    public func addSessionChangeObserver(_ observer: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        sessionChangeObservers.append((id, observer))
        return id
    }

    public func removeSessionChangeObserver(_ id: UUID) {
        sessionChangeObservers.removeAll { $0.id == id }
    }

    private func notifySessionChangeObservers() {
        for observer in sessionChangeObservers { observer.notify() }
    }

    // MARK: - Auth Header Helpers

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
        let client = APIClient(baseURL: url) { [sessionConfiguration] config in
            config.delegate = delegate
            config.sessionConfiguration.timeoutIntervalForRequest = 20
            if let sessionConfiguration {
                config.sessionConfiguration.protocolClasses = sessionConfiguration.protocolClasses
                config.sessionConfiguration.timeoutIntervalForRequest = sessionConfiguration.timeoutIntervalForRequest
            }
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
