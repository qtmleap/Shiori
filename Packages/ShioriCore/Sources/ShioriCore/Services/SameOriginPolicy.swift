import Foundation

/// Requests to Jellyfin carry the access token in headers, which `URLSession` repeats when it follows a redirect. They
/// may therefore only be redirected within the same origin.
enum SameOriginPolicy {
    static func isSameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs = origin(of: lhs), let rhs = origin(of: rhs) else { return false }
        return lhs == rhs
    }

    /// The request to follow, or `nil` to stop at the redirect response.
    static func redirect(of original: URLRequest?, to request: URLRequest) -> URLRequest? {
        guard let original, isAuthenticated(original) else { return request }
        return isSameOrigin(original.url, request.url) ? request : nil
    }

    private static func isAuthenticated(_ request: URLRequest) -> Bool {
        ["Authorization", JellyfinClient.accessTokenHeader].contains { request.value(forHTTPHeaderField: $0) != nil }
    }

    private static func origin(of url: URL?) -> [String]? {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        return [scheme, host, String(url.port ?? defaultPort)]
    }
}

/// Applies `SameOriginPolicy` to a session.
final class SameOriginAuthRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void,
    ) {
        completionHandler(SameOriginPolicy.redirect(of: task.originalRequest, to: request))
    }
}
