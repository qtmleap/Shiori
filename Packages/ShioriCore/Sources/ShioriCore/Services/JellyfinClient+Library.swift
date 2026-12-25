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

    /// Fetches every Book in the library as one verified snapshot (paged, with a stable confirmed total).
    /// Any partial, duplicated, or session-inconsistent result throws instead of returning incomplete data.
    public func fetchAllBooks() async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        let client = try makeAPIClient(baseURL: session.serverURL, token: token)
        return try await JellyfinBookSnapshot.fetchAll(
            sessionKey: { [weak self] in
                guard let self, let session = self.session, let token = accessToken else { return nil }
                return JellyfinSnapshotSessionKey(serverURL: session.serverURL, userId: session.userId, token: token)
            },
            fetchPage: { [weak self] startIndex, limit in
                do {
                    let req = Request<JellyfinItemsResponse>(
                        path: "/Users/\(session.userId)/Items",
                        method: .get,
                        query: JellyfinBookSnapshot.pageQuery(startIndex: startIndex, limit: limit),
                    )
                    let response = try await client.send(req).value
                    return JellyfinBookPage(items: response.items, totalRecordCount: response.totalRecordCount)
                } catch {
                    throw self?.mapError(error) ?? error
                }
            },
        )
    }

    /// Carries no credentials; load it with `coverImageURLRequest(itemId:tag:maxWidth:)`. `nil` when signed out.
    public func coverImageURL(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URL? {
        guard let session, accessToken != nil else { return nil }
        var components = URLComponents(string: "\(session.serverURL)/Items/\(itemId)/Images/Primary")
        var items = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90"),
        ]
        if let tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        components?.queryItems = items
        return components?.url
    }

    /// Cover request authenticated through headers, so the token never ends up in URLs, caches or logs.
    public func coverImageURLRequest(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URLRequest? {
        guard let token = accessToken,
              let url = coverImageURL(itemId: itemId, tag: tag, maxWidth: maxWidth) else { return nil }
        return authenticatedRequest(url: url, token: token)
    }

    private func authenticatedRequest(url: URL, token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(authHeader(token: token), forHTTPHeaderField: "Authorization")
        request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        return request
    }

    public func downloadURLRequest(for itemId: String) throws -> URLRequest {
        guard let session, let token = accessToken else {
            throw JellyfinError.notAuthenticated
        }
        guard let url = URL(string: "\(session.serverURL)/Items/\(itemId)/Download") else {
            throw JellyfinError.invalidURL
        }
        return authenticatedRequest(url: url, token: token)
    }
}
