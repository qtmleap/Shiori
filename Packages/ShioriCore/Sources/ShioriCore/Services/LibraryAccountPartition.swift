import Foundation

/// Whose downloaded remote books stay visible while signed out.
enum OfflineScopePolicy: Codable, Equatable, Sendable {
    /// Nobody's: only local books are shown.
    case nobody
    /// This account's, as far as they are downloaded: nothing else could be opened.
    case scope(JellyfinLibraryScope)
}

/// Every known book, sorted by whether the current viewer may see it. Books outside `visible` stay stored untouched.
struct LibraryAccountPartition: Sendable {
    /// Decides what is visible. Two equal contexts split the same rows the same way.
    struct Context: Equatable, Sendable {
        enum Viewer: Equatable, Sendable {
            case account(JellyfinLibraryScope)
            /// Signed out, but keeping the downloads of this account. Only rows whose file is among `localFileNames` are
            /// visible.
            case downloads(of: JellyfinLibraryScope, localFileNames: Set<String>)
            /// Signed out without a retained account.
            case nobody
            /// Signed out, and never asked: installs from before accounts were separated. As with `downloads`, only
            /// rows whose file is among `localFileNames` are visible: nothing else could be opened.
            case undecided(localFileNames: Set<String>)

            /// The files that limit what is visible; `nil` when everything of the viewer is.
            var requiredFileNames: Set<String>? {
                switch self {
                    case let .downloads(_, names), let .undecided(names): names
                    case .account, .nobody: nil
                }
            }
        }

        var viewer: Viewer
        /// The account that unstamped rows of a server belong to, by normalized server URL.
        var recordedLegacyOwners: [String: JellyfinLibraryScope]
    }

    /// Local books and samples, and the viewer's remote books the server still lists.
    private(set) var visible: [MangaItem] = []
    /// The viewer's remote books that disappeared from the server or, while signed out, are not downloaded.
    private(set) var hidden: [String: MangaItem] = [:]
    /// Remote books of other accounts.
    private(set) var inactive: [String: MangaItem] = [:]
    /// Remote books that do not say whose they are.
    private(set) var ambiguous: [String: MangaItem] = [:]
    private var annotatedHiddenIds: Set<String> = []

    init(_ rows: [MangaItem], context: Context) {
        let viewer = Self.resolve(context.viewer, rows: rows)
        func isOffered(_ row: MangaItem) -> Bool {
            guard let names = context.viewer.requiredFileNames else { return true }
            return DownloadManager.hasFile(for: row, among: names)
        }
        let legacyOwner = viewer.scope.flatMap {
            Self.legacyOwner(for: $0, among: rows, recorded: context.recordedLegacyOwners)
        }
        for row in rows {
            let isStamped = row.jellyfinServerId != nil && row.jellyfinUserId != nil
            if row.source != .jellyfin {
                visible.append(row)
            } else if viewer.owns(row, legacyOwner: legacyOwner) {
                let isOffered = isOffered(row)
                if isOffered, row.remoteMissingSince == nil {
                    visible.append(row)
                } else {
                    hidden[row.id] = row
                    if isOffered {
                        annotatedHiddenIds.insert(row.id)
                    }
                }
            } else if isStamped {
                inactive[row.id] = row
            } else {
                ambiguous[row.id] = row
            }
        }
    }

    /// Books whose bookmarks and history may be shown. Those the server no longer lists are included, so both are in place
    /// when the book comes back. Those that are merely not downloaded are not: their entries would lead nowhere.
    var annotatedBookIds: Set<String> {
        Set(visible.map(\.id)).union(annotatedHiddenIds)
    }

    // MARK: - Legacy Ownership

    /// `scope` when unstamped rows of its server can only be its own: it is the recorded owner, or nothing is recorded
    /// yet and no stored row belongs to another user of that server. `nil` otherwise.
    static func legacyOwner(
        for scope: JellyfinLibraryScope,
        among rows: [MangaItem],
        recorded: [String: JellyfinLibraryScope],
    ) -> JellyfinLibraryScope? {
        let url = JellyfinLibraryScope.normalizedURL(scope.serverURL)
        guard !url.isEmpty, let serverId = scope.stableServerId, let userId = scope.stableUserId else { return nil }
        if let owner = recorded[url] {
            return owner.isSameAccount(as: scope) ? scope : nil
        }
        let isShared = rows.contains { row in
            guard row.source == .jellyfin, let theirs = row.jellyfinUserId, theirs != userId else { return false }
            return row.jellyfinServerId == serverId || scope.urlMatches(row)
        }
        return isShared ? nil : scope
    }

    // MARK: - Viewer

    private enum ResolvedViewer {
        case account(JellyfinLibraryScope)
        case nobody
        /// No row is stamped and all come from one server: a single-account library from before stamps existed.
        case ownerOfUnstampedRows

        var scope: JellyfinLibraryScope? {
            if case let .account(scope) = self {
                return scope
            }
            return nil
        }

        func owns(_ row: MangaItem, legacyOwner: JellyfinLibraryScope?) -> Bool {
            switch self {
                case let .account(scope): scope.owns(row, verifiedLegacyOwner: legacyOwner)
                case .nobody: false
                case .ownerOfUnstampedRows: true
            }
        }
    }

    /// An undecided viewer may only see remote books when all of them can belong to one account.
    private static func resolve(_ viewer: Context.Viewer, rows: [MangaItem]) -> ResolvedViewer {
        switch viewer {
            case let .account(scope), let .downloads(scope, _): return .account(scope)
            case .nobody: return .nobody
            case .undecided: break
        }
        var accounts: [JellyfinLibraryScope] = []
        var unstampedOrigins = Set<[String]>()
        for row in rows where row.source == .jellyfin {
            let url = row.serverURL ?? ""
            if let serverId = row.jellyfinServerId, let userId = row.jellyfinUserId {
                let scope = JellyfinLibraryScope(serverId: serverId, userId: userId, serverURL: url)
                if !accounts.contains(where: { $0.isSameAccount(as: scope) }) {
                    accounts.append(scope)
                }
            } else {
                unstampedOrigins.insert([
                    JellyfinLibraryScope.normalizedURL(url), row.jellyfinServerId ?? "", row.jellyfinUserId ?? "",
                ])
            }
        }
        if accounts.count == 1 {
            return .account(accounts[0])
        }
        return accounts.isEmpty && unstampedOrigins.count <= 1 ? .ownerOfUnstampedRows : .nobody
    }
}
