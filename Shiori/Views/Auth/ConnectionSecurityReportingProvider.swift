import Foundation
import JellyfinSDK

/// Passes every sign-in request on and reports connections that iOS blocked for not being encrypted: the sign-in screen
/// itself only says that the server cannot be reached.
struct ConnectionSecurityReportingProvider: JellyfinAuthProvider {
    let base: any JellyfinAuthProvider
    let reportBlocked: @MainActor @Sendable () -> Void

    func discoverServer(rawInput: String) async throws -> DiscoveredServer {
        try await reporting { try await base.discoverServer(rawInput: rawInput) }
    }

    func authenticate(
        serverURL: URL, serverInfo: PublicServerInfo?, username: String, password: String,
    ) async throws -> AuthenticatedSession {
        try await reporting {
            try await base.authenticate(
                serverURL: serverURL, serverInfo: serverInfo, username: username, password: password,
            )
        }
    }

    func initiateQuickConnect(serverURL: URL) async throws -> QuickConnectSession {
        try await reporting { try await base.initiateQuickConnect(serverURL: serverURL) }
    }

    func pollQuickConnect(
        _ session: QuickConnectSession, serverInfo: PublicServerInfo?,
    ) async throws -> QuickConnectPollStatus {
        try await reporting { try await base.pollQuickConnect(session, serverInfo: serverInfo) }
    }

    private func reporting<Value: Sendable>(_ request: () async throws -> Value) async throws -> Value {
        do {
            return try await request()
        } catch {
            if ConnectionSecurityFeedback.isBlocked(error) { await reportBlocked() }
            throw error
        }
    }
}
