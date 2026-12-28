import Alamofire
import Foundation

extension JellyfinClient {
    private static let allHTTPStatusCodes = Set(100 ..< 600)
    /// Replaces the redirect policy of the session for a request that `allowsHTTPSUpgrade`.
    private static let discoveryRedirector = Redirector(behavior: .modify { task, request, response in
        SameOriginPolicy.discoveryRedirect(of: task.originalRequest, from: response.url, to: request)
    })

    /// Returns a cached `Session` for (baseURL, token); creates one (and its `URLSession`) only on first use.
    func makeSession(baseURL: String, token: String? = nil) throws -> Session {
        let cacheKey = "\(baseURL)\u{1F}\(token ?? "")"
        if let cached = sessionCache[cacheKey] {
            return cached
        }
        let session = try makeUncachedSession(baseURL: baseURL, token: token, authHeader: authHeader(token: token))
        if sessionCache.count > 8 {
            sessionCache.removeAll()
        }
        sessionCache[cacheKey] = session
        return session
    }

    /// - Parameter totalTimeout: Limits each request from start to end, unlike the usual timeout between packets.
    func makeUncachedSession(
        baseURL: String,
        token: String?,
        authHeader: String,
        totalTimeout: TimeInterval? = nil,
    ) throws -> Session {
        _ = try JellyfinURLBuilder.validatedBaseURL(baseURL)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        if let sessionConfiguration {
            configuration.protocolClasses = sessionConfiguration.protocolClasses
            configuration.timeoutIntervalForRequest = sessionConfiguration.timeoutIntervalForRequest
        }
        if let totalTimeout {
            configuration.timeoutIntervalForResource = totalTimeout
        }
        let redirector = Redirector(behavior: .modify { task, request, _ in
            SameOriginPolicy.redirect(of: task.originalRequest, to: request)
        })
        return Session(
            configuration: configuration,
            interceptor: JellyfinAuthInterceptor(authHeader: authHeader, token: token),
            redirectHandler: redirector,
        )
    }

    /// Sends `request` and decodes its answer.
    /// - Throws: `CancellationError`, `JellyfinError` for an unusable URL or answer, or the `URLError` of a connection
    ///   that failed.
    func send<R: RequestType>(_ request: R, baseURL: String, token: String? = nil) async throws -> R.ResponseType {
        try await sendReportingURL(request, baseURL: baseURL, token: token).value
    }

    /// `send(_:baseURL:token:)`, along with the address that answered, which a redirect may have changed.
    func sendReportingURL<R: RequestType>(
        _ request: R,
        baseURL: String,
        token: String? = nil,
    ) async throws -> (value: R.ResponseType, url: URL?) {
        try Task.checkCancellation()
        let url = try JellyfinURLBuilder.validatedBaseURL(baseURL)
        let urlRequest = try request.asURLRequest(baseURL: url, encoder: JSONEncoder())
        let session = try makeSession(baseURL: baseURL, token: token)
        // A `Session` cancels its requests when it goes away. Signing in or out empties the cache, which must not abort
        // what is still under way.
        defer { withExtendedLifetime(session) {} }

        // Every status may come without a body here, so that the status decides about the error, not the missing body.
        let dataRequest = session.request(urlRequest)
        if request.allowsHTTPSUpgrade, token?.isEmpty != false {
            dataRequest.redirect(using: Self.discoveryRedirector)
        }
        let response = await dataRequest
            .serializingData(automaticallyCancelling: true, emptyResponseCodes: Self.allHTTPStatusCodes)
            .response

        if Task.isCancelled {
            throw CancellationError()
        }
        if let error = response.error, Self.isCancellation(error) {
            throw CancellationError()
        }
        if let statusCode = response.response?.statusCode, !(200 ..< 300).contains(statusCode) {
            throw JellyfinError.httpError(statusCode: statusCode, message: nil)
        }
        if let error = response.error {
            throw mapError(error)
        }
        guard let statusCode = response.response?.statusCode else { throw URLError(.badServerResponse) }
        let value = try await Self.decode(response.data ?? Data(), statusCode: statusCode, for: request)
        try Task.checkCancellation()
        return (value, response.response?.url)
    }

    /// `nonisolated` and `async`, so it runs off the main actor: decoding a page of the library would stall the UI.
    private nonisolated static func decode<R: RequestType>(
        _ data: Data,
        statusCode: Int,
        for request: R,
    ) async throws -> R.ResponseType {
        if let empty = Empty.value as? R.ResponseType {
            guard !data.isEmpty || request.emptyResponseCodes.contains(statusCode) else {
                throw JellyfinError.decodingFailed
            }
            return empty
        }
        if let raw = data as? R.ResponseType {
            return raw
        }
        do {
            return try JSONDecoder().decode(R.ResponseType.self, from: data)
        } catch {
            throw JellyfinError.decodingFailed
        }
    }

    /// The error callers know, for one of Alamofire's. Everything else is returned as it is.
    func mapError(_ error: any Error) -> any Error {
        if Self.isCancellation(error) {
            return CancellationError()
        }
        guard let error = error as? AFError else { return error }
        switch error {
            case let .responseValidationFailed(reason: .unacceptableStatusCode(code)):
                return JellyfinError.httpError(statusCode: code, message: nil)
            case let .sessionTaskFailed(underlying),
                 let .requestAdaptationFailed(underlying),
                 let .createURLRequestFailed(underlying):
                return underlying
            case .responseSerializationFailed:
                return JellyfinError.decodingFailed
            default:
                return error
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return true
        }
        guard let error = error as? AFError else { return false }
        return error.isExplicitlyCancelledError || error.underlyingError.map(isCancellation) ?? false
    }
}
