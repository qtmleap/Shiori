import Foundation
import Get

extension JellyfinClient {
    // MARK: - Library Browsing

    public func fetchUserViews() async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        let client = try makeAPIClient(baseURL: session.serverURL, token: token)
        do {
            let response: JellyfinItemsResponse = try await client.send(Request(path: "/Users/\(session.userId)/Views")).value
            return response.items
        } catch {
            throw mapError(error)
        }
    }

    public func fetchItems(
        parentId: String? = nil,
        recursive: Bool = false,
        searchTerm: String? = nil,
        onlyBooks: Bool = false,
    ) async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        let client = try makeAPIClient(baseURL: session.serverURL, token: token)

        var query: [(String, String?)] = [
            ("Fields", "Overview,Path,DateCreated,UserData,Tags,Genres,People,ParentId,ProductionYear,PremiereDate"),
            ("SortBy", "IsFolder,SortName"),
            ("SortOrder", "Ascending"),
            ("Recursive", recursive ? "true" : "false"),
            ("IncludeItemTypes", onlyBooks ? "Book" : "Book,Folder,BoxSet,CollectionFolder"),
        ]
        if let parentId {
            query.append(("ParentId", parentId))
        }
        if let searchTerm, !searchTerm.trimmingCharacters(in: .whitespaces).isEmpty {
            query.append(("SearchTerm", searchTerm))
        }

        do {
            let req = Request<JellyfinItemsResponse>(
                path: "/Users/\(session.userId)/Items",
                method: .get,
                query: query,
            )
            return try await client.send(req).value.items
        } catch {
            throw mapError(error)
        }
    }

    public func coverImageURL(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URL? {
        guard let session, let token = accessToken else { return nil }
        var components = URLComponents(string: "\(session.serverURL)/Items/\(itemId)/Images/Primary")
        var items = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90"),
            URLQueryItem(name: "api_key", value: token),
        ]
        if let tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        components?.queryItems = items
        return components?.url
    }

    public func downloadURLRequest(for itemId: String) throws -> URLRequest {
        guard let session, let token = accessToken else {
            throw JellyfinError.notAuthenticated
        }
        guard let url = URL(string: "\(session.serverURL)/Items/\(itemId)/Download") else {
            throw JellyfinError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(authHeader(token: token), forHTTPHeaderField: "Authorization")
        request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        return request
    }
}
