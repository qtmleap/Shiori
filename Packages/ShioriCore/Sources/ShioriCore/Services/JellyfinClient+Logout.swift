import Alamofire
import Foundation

extension JellyfinClient {
    private static let logoutTimeout: TimeInterval = 10

    /// Asks the server to forget `token` (`POST /Sessions/Logout`). Best effort: signing out neither waits for it nor learns
    /// how it went. Nothing here goes through the caches of the client, which must not keep a token after it signed out.
    func revokeInBackground(_ token: String, serverURL: String) {
        guard let baseURL = try? JellyfinURLBuilder.validatedBaseURL(serverURL),
              let request = try? JellyfinRequests.Logout().asURLRequest(baseURL: baseURL, encoder: JSONEncoder()),
              let session = try? makeUncachedSession(
                  baseURL: serverURL,
                  token: token,
                  authHeader: Self.authorizationHeader(deviceId: deviceId, token: token),
                  totalTimeout: Self.logoutTimeout,
              )
        else { return }
        // Edits that are already on their way still need the token.
        let unfinished = mutationTails.values.map(\.task)
        Task {
            for task in unfinished {
                await task.value
            }
            _ = await session.request(request).serializingData().response
            withExtendedLifetime(session) {}
        }
    }
}
