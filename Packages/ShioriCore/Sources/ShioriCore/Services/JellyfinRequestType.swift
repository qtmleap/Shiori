import Alamofire
import Foundation

/// One REST endpoint of the Jellyfin server, sent with `JellyfinClient.send(_:baseURL:token:)`.
protocol RequestType: Sendable {
    associatedtype ResponseType: Decodable & Sendable

    var method: HTTPMethod { get }
    /// Unescaped; `JellyfinURLBuilder` validates and escapes each of them once.
    var pathSegments: [String] { get }
    var queryItems: [URLQueryItem] { get }
    var body: (any Encodable & Sendable)? { get }
    var headers: HTTPHeaders { get }
    /// `nil` = the timeout of the session.
    var timeoutInterval: TimeInterval? { get }
    /// Status codes whose empty body is a valid `Empty` answer.
    var emptyResponseCodes: Set<Int> { get }
    /// Lets a request without a token follow a redirect of the same host from `http` to `https`. Never for one that
    /// carries a secret.
    var allowsHTTPSUpgrade: Bool { get }

    func asURLRequest(baseURL: URL, encoder: JSONEncoder) throws -> URLRequest
}

extension RequestType {
    var queryItems: [URLQueryItem] {
        []
    }

    var body: (any Encodable & Sendable)? {
        nil
    }

    var headers: HTTPHeaders {
        [:]
    }

    var timeoutInterval: TimeInterval? {
        nil
    }

    var emptyResponseCodes: Set<Int> {
        [204, 205]
    }

    var allowsHTTPSUpgrade: Bool {
        false
    }

    /// Only a request with a body gets one, along with its `Content-Type`.
    func asURLRequest(baseURL: URL, encoder: JSONEncoder) throws -> URLRequest {
        let url = try JellyfinURLBuilder.buildURL(baseURL: baseURL, pathSegments: pathSegments, queryItems: queryItems)
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method.rawValue
        if let timeoutInterval {
            urlRequest.timeoutInterval = timeoutInterval
        }
        for header in headers {
            urlRequest.setValue(header.value, forHTTPHeaderField: header.name)
        }
        if let body {
            urlRequest.httpBody = try encoder.encode(body)
            if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
                urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        return urlRequest
    }
}

extension RequestType where ResponseType == Empty {
    /// Jellyfin answers mutations with 204, or with 200 and a DTO nobody needs.
    var emptyResponseCodes: Set<Int> {
        [200, 204, 205]
    }
}

enum JellyfinURLBuilder {
    static func validatedBaseURL(_ raw: String) throws -> URL {
        guard let url = URL(string: raw), isServerURL(url) else { throw JellyfinError.invalidURL }
        return url
    }

    /// Appends `pathSegments` to `baseURL`, whose own path (a reverse-proxy prefix) is kept. Every segment is escaped
    /// exactly once, so none can add further segments, a query or a fragment, or climb up the path.
    static func buildURL(baseURL: URL, pathSegments: [String], queryItems: [URLQueryItem] = []) throws -> URL {
        guard isServerURL(baseURL), !pathSegments.isEmpty else { throw JellyfinError.invalidURL }
        var url = baseURL
        for segment in pathSegments {
            guard !segment.isEmpty, segment != ".", segment != ".." else { throw JellyfinError.invalidURL }
            url = url.appending(component: segment, directoryHint: .notDirectory)
        }
        guard !queryItems.isEmpty else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw JellyfinError.invalidURL
        }
        components.queryItems = queryItems
        guard let finalURL = components.url else { throw JellyfinError.invalidURL }
        return finalURL
    }

    private static func isServerURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host else { return false }
        return (scheme == "http" || scheme == "https") && !host.isEmpty
    }
}

/// Adds the headers every Jellyfin request carries. Never touches the body or its `Content-Type`.
struct JellyfinAuthInterceptor: RequestInterceptor {
    let authHeader: String
    let token: String?

    func adapt(
        _ urlRequest: URLRequest,
        for _: Session,
        completion: @escaping @Sendable (Result<URLRequest, any Error>) -> Void,
    ) {
        var request = urlRequest
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        if request.value(forHTTPHeaderField: "Accept") == nil {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: JellyfinClient.accessTokenHeader)
        }
        completion(.success(request))
    }
}
