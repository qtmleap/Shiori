import Foundation

private final class LibraryEventsSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let onOpen: @Sendable () -> Void

    init(onOpen: @escaping @Sendable () -> Void) {
        self.onOpen = onOpen
    }

    func urlSession(
        _: URLSession,
        webSocketTask _: URLSessionWebSocketTask,
        didOpenWithProtocol _: String?,
    ) {
        onOpen()
    }
}

extension JellyfinClient {
    /// Authenticated WebSocket upgrade request for the current session.
    ///
    /// Uses the same `Authorization` / `X-Emby-Token` headers as REST calls; the URL carries no credentials.
    func libraryEventsRequest() throws -> URLRequest {
        guard let session, let token = accessToken, !token.isEmpty else {
            throw JellyfinError.notAuthenticated
        }
        guard let url = JellyfinLibraryEventsEndpoint.webSocketURL(serverURL: session.serverURL) else {
            throw JellyfinError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(authHeader(token: token), forHTTPHeaderField: "Authorization")
        request.setValue(token, forHTTPHeaderField: Self.accessTokenHeader)
        request.timeoutInterval = 20
        return request
    }

    /// Streams `LibraryChanged` notifications (preceded by `.connected`) for the current session.
    ///
    /// The stream finishes with an error when the socket fails and finishes normally when the server closes it.
    /// Terminating the consumer (cancellation or `break`) tears the socket down.
    public func libraryEvents() throws -> AsyncThrowingStream<JellyfinLibraryEvent, Error> {
        let request = try libraryEventsRequest()
        return AsyncThrowingStream { continuation in
            let delegate = LibraryEventsSocketDelegate { continuation.yield(.connected) }
            let urlSession = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            let socket = urlSession.webSocketTask(with: request)
            let pump = Task {
                var keepAlive: Task<Void, Never>?
                defer { keepAlive?.cancel() }
                socket.resume()
                do {
                    while !Task.isCancelled {
                        let frame = try await socket.receive()
                        guard case let .string(text) = frame else { continue }
                        switch JellyfinSocketMessage.parse(text) {
                            case .libraryChanged:
                                continuation.yield(.libraryChanged)
                            case let .forceKeepAlive(timeout):
                                keepAlive?.cancel()
                                let interval = JellyfinLibraryEventsEndpoint.keepAliveInterval(serverTimeout: timeout)
                                keepAlive = Task {
                                    while !Task.isCancelled {
                                        try? await socket.send(.string(JellyfinSocketMessage.keepAliveFrame))
                                        try? await Task.sleep(for: .seconds(interval))
                                    }
                                }
                            case .other:
                                break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                pump.cancel()
                socket.cancel(with: .goingAway, reason: nil)
                urlSession.invalidateAndCancel()
            }
        }
    }
}
