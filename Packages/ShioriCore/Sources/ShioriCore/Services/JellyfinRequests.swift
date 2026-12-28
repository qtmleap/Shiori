import Alamofire
import Foundation

/// The Jellyfin endpoints Shiori uses, apart from the password sign-in (`JellyfinSDK`) and file transfers.
enum JellyfinRequests {
    // MARK: - Server Probe & Quick Connect

    struct PublicInfo: RequestType {
        typealias ResponseType = JellyfinPublicInfo

        let method = HTTPMethod.get
        let pathSegments = ["System", "Info", "Public"]
        let allowsHTTPSUpgrade = true
    }

    /// Answers with a bare `true` / `false`, which not every server version sends as JSON.
    struct QuickConnectEnabled: RequestType {
        typealias ResponseType = Data

        let method = HTTPMethod.get
        let pathSegments = ["QuickConnect", "Enabled"]
    }

    struct InitiateQuickConnect: RequestType {
        typealias ResponseType = QuickConnectResult

        let method = HTTPMethod.post
        let pathSegments = ["QuickConnect", "Initiate"]
    }

    struct CheckQuickConnect: RequestType {
        typealias ResponseType = QuickConnectResult

        let secret: String

        let method = HTTPMethod.get
        let pathSegments = ["QuickConnect", "Connect"]
        var queryItems: [URLQueryItem] {
            [URLQueryItem(name: "secret", value: secret)]
        }
    }

    struct AuthenticateWithQuickConnect: RequestType {
        typealias ResponseType = JellyfinAuthResponse

        struct Body: Encodable, Sendable {
            let secret: String

            enum CodingKeys: String, CodingKey {
                case secret = "Secret"
            }
        }

        let secret: String

        let method = HTTPMethod.post
        let pathSegments = ["Users", "AuthenticateWithQuickConnect"]
        var body: (any Encodable & Sendable)? {
            Body(secret: secret)
        }
    }

    // MARK: - Signing Out

    /// Invalidates the token it is sent with.
    struct Logout: RequestType {
        typealias ResponseType = Empty

        let method = HTTPMethod.post
        let pathSegments = ["Sessions", "Logout"]
    }

    // MARK: - Library

    struct UserViews: RequestType {
        typealias ResponseType = JellyfinItemsResponse

        let userId: String

        let method = HTTPMethod.get
        var pathSegments: [String] {
            ["Users", userId, "Views"]
        }
    }

    struct UserItems: RequestType {
        typealias ResponseType = JellyfinItemsResponse

        let userId: String
        let queryItems: [URLQueryItem]

        let method = HTTPMethod.get
        var pathSegments: [String] {
            ["Users", userId, "Items"]
        }

        init(userId: String, query: [(String, String?)]) {
            self.userId = userId
            queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
    }

    // MARK: - User Data

    struct UserData: RequestType {
        typealias ResponseType = JellyfinUserData

        let userId: String
        let itemId: String

        let method = HTTPMethod.get
        var pathSegments: [String] {
            ["Users", userId, "Items", itemId, "UserData"]
        }
    }

    struct UpdateUserData: RequestType {
        typealias ResponseType = Empty

        let userId: String
        let itemId: String
        let update: JellyfinUserDataUpdate

        let method = HTTPMethod.post
        var pathSegments: [String] {
            ["Users", userId, "Items", itemId, "UserData"]
        }

        var body: (any Encodable & Sendable)? {
            update
        }
    }

    struct SetFavorite: RequestType {
        typealias ResponseType = Empty

        let userId: String
        let itemId: String
        let isFavorite: Bool

        var method: HTTPMethod {
            isFavorite ? .post : .delete
        }

        var pathSegments: [String] {
            ["Users", userId, "FavoriteItems", itemId]
        }
    }

    /// Also resets the position on the server.
    struct MarkUnplayed: RequestType {
        typealias ResponseType = Empty

        let userId: String
        let itemId: String

        let method = HTTPMethod.delete
        var pathSegments: [String] {
            ["Users", userId, "PlayedItems", itemId]
        }
    }
}
