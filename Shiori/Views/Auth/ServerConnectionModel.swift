import Foundation
import Observation
import ShioriCore
import SwiftUI

/// The Jellyfin calls the connection screen makes (`JellyfinClient` in the app, a script in tests).
@MainActor
protocol ServerConnecting {
    func fetchPublicInfo(serverURL: String) async throws -> (normalizedURL: String, info: JellyfinPublicInfo)
    func initiateQuickConnect(serverURL: String) async throws -> QuickConnectResult
    func checkQuickConnect(serverURL: String, secret: String) async throws -> QuickConnectResult
    /// Neither `authenticate` signs in: nothing is stored or active until `installSession`.
    func authenticate(
        serverURL: String, serverInfo: JellyfinPublicInfo, quickConnectSecret: String,
    ) async throws -> JellyfinSession
    func authenticate(serverURL: String, username: String, password: String) async throws -> JellyfinSession
    func installSession(_ session: JellyfinSession)
}

extension JellyfinClient: ServerConnecting {}

/// State and sign-in flows of `ServerConnectionView`.
@MainActor
@Observable
final class ServerConnectionModel {
    enum AuthMethod: String, CaseIterable, Identifiable {
        case quickConnect = "Quick Connect"
        case password = "パスワード"

        var id: String { rawValue }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    }

    /// What a sign-in needs from the screen it runs on.
    struct Services {
        let client: any ServerConnecting
        let syncLibrary: @MainActor () async -> JellyfinSyncOutcome
        /// Tells the user that the first sync failed although the sign-in worked.
        let reportSyncFailure: @MainActor (String) -> Void
        /// Reports success and closes the screen.
        let finish: @MainActor () -> Void
    }

    static let pollInterval = Duration.seconds(2)
    static let pollLimit = 120

    var authMethod: AuthMethod = .quickConnect
    var serverURLInput = ""
    var username = ""
    var password = ""
    var copiedToast = false
    private(set) var quickConnectCode: String?
    private(set) var isLoading = false
    private(set) var isPolling = false
    private(set) var errorMessage: String? {
        didSet {
            if errorMessage != nil { errorRevision += 1 }
        }
    }

    /// Bumped with every new error, so that a repeated message is announced again.
    private(set) var errorRevision = 0

    @ObservationIgnored private(set) var pollingTask: Task<Void, Never>?
    /// Bumped whenever an attempt is started or abandoned: work still in flight for an older one must leave the state
    /// alone and never report success.
    @ObservationIgnored private var attemptGeneration = 0
    @ObservationIgnored private var isDismissed = false
    @ObservationIgnored private var didFinish = false
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    var hasServerURL: Bool {
        !serverURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSubmit: Bool {
        guard !isLoading && hasServerURL else { return false }
        switch authMethod {
            case .quickConnect:
                return true
            case .password:
                return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func authMethodDidChange() {
        errorMessage = nil
        stopPolling()
    }

    /// Abandons the current attempt, whichever way it signs in.
    func stopPolling() {
        attemptGeneration += 1
        pollingTask?.cancel()
        pollingTask = nil
        isPolling = false
        isLoading = false
    }

    /// The screen is closing for good: nothing may start, change state or report success from here on.
    func dismiss() {
        isDismissed = true
        stopPolling()
    }

    func connectWithQuickConnect(using services: Services) async {
        guard !isDismissed else { return }
        let generation = beginAttempt()
        copiedToast = false
        defer {
            if attemptGeneration == generation { isLoading = false }
        }

        do {
            let (normalized, info) = try await services.client.fetchPublicInfo(serverURL: serverURLInput)
            guard isCurrent(generation) else { return }
            serverURLInput = normalized
            let result = try await services.client.initiateQuickConnect(serverURL: normalized)
            guard isCurrent(generation) else { return }
            quickConnectCode = result.code
            beginPolling(url: normalized, info: info, secret: result.secret, services: services, generation: generation)
        } catch {
            guard isCurrent(generation) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loginWithPassword(using services: Services) async {
        guard !isDismissed else { return }
        let generation = beginAttempt()
        defer {
            if attemptGeneration == generation { isLoading = false }
        }

        do {
            let (normalized, _) = try await services.client.fetchPublicInfo(serverURL: serverURLInput)
            guard isCurrent(generation) else { return }
            serverURLInput = normalized
            let session = try await services.client.authenticate(
                serverURL: normalized,
                username: username.trimmingCharacters(in: .whitespaces),
                password: password,
            )
            await signIn(session, using: services, generation: generation)
        } catch {
            guard isCurrent(generation) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func beginAttempt() -> Int {
        stopPolling()
        errorMessage = nil
        isLoading = true
        return attemptGeneration
    }

    private func isCurrent(_ generation: Int) -> Bool {
        attemptGeneration == generation && !Task.isCancelled && !isDismissed
    }

    private func beginPolling(
        url: String, info: JellyfinPublicInfo, secret: String, services: Services, generation: Int,
    ) {
        isPolling = true
        let sleep = sleep
        pollingTask = Task {
            for _ in 0 ..< Self.pollLimit {
                guard isCurrent(generation) else { return }
                try? await sleep(Self.pollInterval)
                guard isCurrent(generation) else { return }

                do {
                    let status = try await services.client.checkQuickConnect(serverURL: url, secret: secret)
                    guard isCurrent(generation) else { return }
                    if status.authenticated == true {
                        let session = try await services.client.authenticate(
                            serverURL: url,
                            serverInfo: info,
                            quickConnectSecret: secret,
                        )
                        guard isCurrent(generation) else { return }
                        isPolling = false
                        await signIn(session, using: services, generation: generation)
                        return
                    }
                } catch {
                    // Retry transient poll failures
                }
            }
            guard isCurrent(generation) else { return }
            isPolling = false
            errorMessage = String(localized: "タイムアウトしました。再発行してください。")
        }
    }

    private func signIn(_ session: JellyfinSession, using services: Services, generation: Int) async {
        // An abandoned attempt must leave the login as it is. No `await` between this check and the install.
        guard isCurrent(generation) else { return }
        services.client.installSession(session)
        let outcome = await services.syncLibrary()
        // Also after the screen was closed meanwhile: the login stands and the library is still out of date.
        if isCurrent(generation) || isDismissed, let message = SyncFeedback.errorMessage(for: outcome) {
            services.reportSyncFailure(message)
        }
        guard isCurrent(generation), !didFinish else { return }
        didFinish = true
        services.finish()
    }
}
