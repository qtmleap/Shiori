import Foundation

extension JellyfinClient {
    // MARK: - Library Browsing

    public func fetchUserViews() async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        return try await authenticatedFetch {
            let request = JellyfinRequests.UserViews(userId: session.userId)
            return try await send(request, baseURL: session.serverURL, token: token).items
        }
    }

    public func fetchItems(
        parentId: String? = nil,
        recursive: Bool = false,
        searchTerm: String? = nil,
        onlyBooks: Bool = false,
    ) async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }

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

        return try await authenticatedFetch {
            let request = JellyfinRequests.UserItems(userId: session.userId, query: query)
            return try await send(request, baseURL: session.serverURL, token: token).items
        }
    }

    /// Fetches every Book in the library as one verified snapshot (paged, with a stable confirmed total).
    /// Any partial, duplicated, or session-inconsistent result throws instead of returning incomplete data.
    public func fetchAllBooks() async throws -> [JellyfinBaseItem] {
        guard let session, let token = accessToken else { throw JellyfinError.notAuthenticated }
        return try await JellyfinBookSnapshot.fetchAll(
            sessionKey: { [weak self] in
                guard let self, let session = self.session, let token = accessToken else { return nil }
                return JellyfinSnapshotSessionKey(serverURL: session.serverURL, userId: session.userId, token: token)
            },
            fetchPage: { startIndex, limit in
                try await authenticatedFetch {
                    let query = JellyfinBookSnapshot.pageQuery(startIndex: startIndex, limit: limit)
                    let request = JellyfinRequests.UserItems(userId: session.userId, query: query)
                    let response = try await send(request, baseURL: session.serverURL, token: token)
                    return JellyfinBookPage(items: response.items, totalRecordCount: response.totalRecordCount)
                }
            },
        )
    }

    /// Carries no credentials; load it with `coverImageURLRequest(itemId:tag:maxWidth:)`. `nil` when signed out.
    public func coverImageURL(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URL? {
        guard let session, accessToken != nil else { return nil }
        var items = [
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
            URLQueryItem(name: "quality", value: "90"),
        ]
        if let tag, !tag.isEmpty {
            items.append(URLQueryItem(name: "tag", value: tag))
        }
        return try? JellyfinURLBuilder.buildURL(
            baseURL: JellyfinURLBuilder.validatedBaseURL(session.serverURL),
            pathSegments: ["Items", itemId, "Images", "Primary"],
            queryItems: items,
        )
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
        request.setValue(token, forHTTPHeaderField: Self.accessTokenHeader)
        return request
    }

    public func downloadURLRequest(for itemId: String) throws -> URLRequest {
        guard let session, let token = accessToken else {
            throw JellyfinError.notAuthenticated
        }
        let url = try JellyfinURLBuilder.buildURL(
            baseURL: JellyfinURLBuilder.validatedBaseURL(session.serverURL),
            pathSegments: ["Items", itemId, "Download"],
        )
        return authenticatedRequest(url: url, token: token)
    }
}
