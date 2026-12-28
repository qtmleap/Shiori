import Foundation
import JellyfinSDK
import UIKit

/// How Shiori introduces itself when signing in. The device ID is the one `JellyfinClient` sends with every later
/// request, because Jellyfin ties a token to it.
private struct ShioriDeviceMetadata: JellyfinDeviceMetadataProvider {
    let clientName = "Shiori"
    let clientVersion = "1.0.0"
    let deviceName: String
    let deviceId: String
}

/// What a server answered to a sign-in.
struct ServerLoginAnswer {
    let serverName: String?
    let authServerId: String?
    let publicInfoId: String?
    let userId: String
    let username: String
    let accessToken: String
}

extension JellyfinClient {
    // MARK: - SDK Sign-In

    /// The server requests of the sign-in screen. Nothing is stored or active before `installSession(_:)`.
    public var loginProvider: any JellyfinAuthProvider {
        if let cachedLoginProvider {
            return cachedLoginProvider
        }
        let provider = makeLoginProvider()
        cachedLoginProvider = provider
        return provider
    }

    /// Makes a login of the sign-in screen the active one. Throws as `saveSession` does, without activating the login.
    public func installSession(_ login: AuthenticatedSession) throws {
        try installSession(shioriSession(for: login))
    }

    func shioriSession(for login: AuthenticatedSession) -> JellyfinSession {
        makeSession(
            serverURL: login.account.serverURL.absoluteString,
            answer: ServerLoginAnswer(
                serverName: login.account.serverName,
                authServerId: login.account.serverId,
                publicInfoId: login.serverInfo?.id,
                userId: login.account.userId,
                username: login.account.username,
                accessToken: login.accessToken,
            ),
        )
    }

    /// The one place a server's answer becomes a `JellyfinServerSession`. The library of an account is found by its
    /// server and user ID, so both must come out the same however the user signed in.
    func makeSession(serverURL: String, answer: ServerLoginAnswer) -> JellyfinSession {
        let serverSession = JellyfinServerSession(
            serverURL: serverURL,
            serverName: answer.serverName ?? "Jellyfin",
            serverId: Self.resolvedServerId(
                authServerId: answer.authServerId,
                publicInfoId: answer.publicInfoId,
                serverURL: serverURL,
            ),
            userId: answer.userId,
            username: answer.username,
            deviceId: deviceId,
        )
        return JellyfinSession(serverSession: serverSession, accessToken: answer.accessToken)
    }

    /// The errors this client reports, for a failure of an SDK request.
    static func shioriError(for error: any Error) -> any Error {
        guard let error = error as? JellyfinAPIError else { return error }
        if let statusCode = statusCode(of: error) {
            return JellyfinError.httpError(statusCode: statusCode, message: nil)
        }
        return failureWithoutStatus(error)
    }

    private static func statusCode(of error: JellyfinAPIError) -> Int? {
        switch error {
            case .unauthorized: 401
            case .forbidden: 403
            case .notFound: 404
            case .endpointObsolete: 410
            case .rateLimited: 429
            case .serviceUnavailable: 503
            case let .httpError(statusCode): statusCode
            default: nil
        }
    }

    private static func failureWithoutStatus(_ error: JellyfinAPIError) -> any Error {
        switch error {
            case .invalidServerURL: JellyfinError.invalidURL
            case .decodingError: JellyfinError.decodingFailed
            case .quickConnectDisabled: JellyfinError.quickConnectDisabled
            case .cancelled: CancellationError()
            // The system has no code of its own for a refused local network; it reports the device as offline.
            case .networkUnavailable, .localNetworkDenied: URLError(.notConnectedToInternet)
            case .timeout: URLError(.timedOut)
            case .sslError: URLError(.secureConnectionFailed)
            case .untrustedCertificate: URLError(.serverCertificateUntrusted)
            case .insecureConnectionBlocked: URLError(.appTransportSecurityRequiresSecureConnection)
            default: URLError(.cannotConnectToHost)
        }
    }

    private func makeLoginProvider() -> any JellyfinAuthProvider {
        let configuration = AlamofireJellyfinTransport.isolatedConfiguration()
        if let sessionConfiguration {
            configuration.protocolClasses = sessionConfiguration.protocolClasses
            configuration.timeoutIntervalForRequest = sessionConfiguration.timeoutIntervalForRequest
        }
        let transport = AlamofireJellyfinTransport(configuration: configuration)
        let metadata = ShioriDeviceMetadata(deviceName: UIDevice.current.name, deviceId: deviceId)
        // Only the `JellyfinAuthProvider` requests are used, which never touch the store. The login stays where
        // `JellyfinClient` keeps it; `JellyfinCredentialStoreConfiguration.shiori` would move it away from there.
        return JellyfinAuthService(
            client: JellyfinSDK.JellyfinClient(metadata: metadata, transport: transport),
            store: JellyfinCredentialStore(
                configuration: .init(keyPrefix: "shiori.jellyfin.sdk"),
                secrets: SecureKeychainSecretStore.shiori,
            ),
            transport: transport,
        )
    }
}
