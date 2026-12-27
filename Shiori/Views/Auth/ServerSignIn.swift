import Foundation
import JellyfinSDK
import JellyfinSDKUI
import ShioriCore

/// What Shiori does around the SDK's sign-in screen: which flow it shows, and what happens with an accepted login.
@MainActor
struct ServerSignIn {
    let client: ShioriCore.JellyfinClient
    let syncLibrary: @MainActor () async -> JellyfinSyncOutcome
    /// Tells the user that the first sync failed although the sign-in worked.
    let reportSyncFailure: @MainActor (String) -> Void
    let finish: @MainActor () -> Void

    /// Installs the login before the first suspension, so nothing can lose it afterwards. Throws when it could not be
    /// stored, so the screen stays open and says so. A failed first sync is reported, not thrown: the login stands, and
    /// the screen would offer to sign in again.
    func complete(_ login: AuthenticatedSession) async throws {
        try client.installSession(login)
        let outcome = await syncLibrary()
        if let message = SyncFeedback.errorMessage(for: outcome) {
            reportSyncFailure(message)
        }
        finish()
    }

    /// A refused login signs in again against its server, which can still be changed (it may have moved). Otherwise
    /// the flow starts at the server address, filled in with the current one.
    static func loginMode(session: JellyfinServerSession?, isExpired: Bool) -> JellyfinLoginConfiguration.Mode {
        guard let session, let url = URL(string: session.serverURL) else { return .standard() }
        guard isExpired else { return .standard(initialServerURL: url) }
        return .reauthenticate(
            server: PublicServerInfo(id: session.serverId, serverName: session.serverName),
            serverURL: url,
            username: session.username,
            expiredMessage: SyncFeedback.authenticationExpiredMessage,
            locksServer: false,
        )
    }
}
