import Foundation

/// Sign-in endpoints: server probe, password login and Quick Connect.
extension MockJellyfinServer {
    struct Authentication: Sendable {
        var passwords = ["reader": "secret"]
        var isQuickConnectEnabled = true
        /// Answer to the question whether it is enabled.
        var quickConnectStatus = 200
        /// Account that approved the pending Quick Connect code, if any.
        var quickConnectUser: String?
        /// Answers every login attempt instead of checking it.
        var forcedLoginAnswer: (status: Int, body: String)?
        var requests: [URLRequest] = []
    }

    static let quickConnectSecret = "qc secret+1"

    var authenticationRequests: [URLRequest] {
        authentication.withLock { $0.requests }
    }

    /// The user enters the code in the server's dashboard.
    func approveQuickConnect(user: String) {
        authentication.withLock { $0.quickConnectUser = user }
    }

    /// `nil` when the request is not about signing in. A reverse-proxy prefix (`/jellyfin`) is accepted.
    func authenticationAnswer(to request: URLRequest) -> (Int, Data)? {
        guard let path = request.url?.path else { return nil }
        let answers: [String: (inout Authentication, URLRequest) -> (status: Int, body: String)] = [
            "GET /System/Info/Public": { _, _ in (200, #"{"ServerName":"Mock","Id":"srv-1","Version":"10.9.0"}"#) },
            "GET /QuickConnect/Enabled": { state, _ in
                (state.quickConnectStatus, "\(state.isQuickConnectEnabled)")
            },
            "POST /QuickConnect/Initiate": { state, _ in
                state.quickConnectUser = nil
                return (200, Self.quickConnectState(approved: false))
            },
            "GET /QuickConnect/Connect": Self.pollQuickConnect,
            "POST /Users/AuthenticateWithQuickConnect": Self.exchangeQuickConnectSecret,
            "POST /Users/AuthenticateByName": Self.checkPassword,
            "POST /Sessions/Logout": { _, _ in (204, "") },
        ]
        let route = "\(request.httpMethod ?? "GET") "
        guard let answer = answers.first(where: { key, _ in
            key.hasPrefix(route) && path.hasSuffix(key.dropFirst(route.count))
        })?.value else { return nil }
        let result = authentication.withLock { state in
            state.requests.append(request)
            return answer(&state, request)
        }
        return (result.status, Data(result.body.utf8))
    }

    private static func pollQuickConnect(_ state: inout Authentication, _ request: URLRequest) -> (status: Int, body: String) {
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        guard query.first(where: { $0.name.lowercased() == "secret" })?.value == quickConnectSecret else { return (404, "") }
        return (200, quickConnectState(approved: state.quickConnectUser != nil))
    }

    private static func exchangeQuickConnectSecret(
        _ state: inout Authentication,
        _ request: URLRequest,
    ) -> (status: Int, body: String) {
        if let forced = state.forcedLoginAnswer {
            return forced
        }
        guard fields(of: request)["Secret"] == quickConnectSecret, let user = state.quickConnectUser else { return (401, "") }
        return (200, login(user: user))
    }

    private static func checkPassword(_ state: inout Authentication, _ request: URLRequest) -> (status: Int, body: String) {
        if let forced = state.forcedLoginAnswer {
            return forced
        }
        let fields = fields(of: request)
        guard let user = fields["Username"], let password = fields["Pw"], state.passwords[user] == password else {
            return (401, #"{"title":"Unauthorized","status":401}"#)
        }
        return (200, login(user: user))
    }

    private static func fields(of request: URLRequest) -> [String: String] {
        body(of: request).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private static func quickConnectState(approved: Bool) -> String {
        #"{"Secret":"\#(quickConnectSecret)","Code":"123456","Authenticated":\#(approved)}"#
    }

    private static func login(user: String) -> String {
        #"{"User":{"Id":"id-\#(user)","Name":"\#(user)"},"AccessToken":"token-\#(user)","ServerId":"srv-1"}"#
    }
}
