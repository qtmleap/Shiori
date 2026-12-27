import Foundation

/// The Jellyfin server / account a library is bound to.
///
/// Ownership (who may show, refresh, re-stamp, hide or revive a row) relies on the stable IDs persisted on each row:
/// - **Stamped rows** (server and user ID) are owned only when both match exactly.
/// - **Legacy rows** (either ID missing) do not say whose they are. They are owned only when their server URL matches and
///   the caller established that the scope is the only account that used this server (`verifiedLegacyOwner`, see
///   `LibraryAccountPartition`). Otherwise nobody owns them.
/// - Everything else that resolves to the same book ID (local imports, samples, another account's row) is a collision:
///   never overwritten, hidden or revived.
public struct JellyfinLibraryScope: Codable, Sendable, Hashable {
    public let serverId: String
    public let userId: String
    public let serverURL: String

    public init(serverId: String, userId: String, serverURL: String) {
        self.serverId = serverId
        self.userId = userId
        self.serverURL = serverURL
    }

    public init(session: JellyfinServerSession) {
        self.init(serverId: session.serverId, userId: session.userId, serverURL: session.serverURL)
    }

    var stableServerId: String? {
        Self.nonEmpty(serverId)
    }

    var stableUserId: String? {
        Self.nonEmpty(userId)
    }

    static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func normalizedURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    /// Same server and user; the URL a server is reached under may change.
    func isSameAccount(as other: JellyfinLibraryScope) -> Bool {
        guard let serverId = stableServerId, let userId = stableUserId else { return self == other }
        return serverId == other.stableServerId && userId == other.stableUserId
    }

    func urlMatches(_ book: MangaItem) -> Bool {
        guard let url = book.serverURL, !Self.normalizedURL(serverURL).isEmpty else { return false }
        return Self.normalizedURL(url) == Self.normalizedURL(serverURL)
    }

    /// Without `verifiedLegacyOwner`, rows that do not carry both IDs are never owned.
    public func owns(_ book: MangaItem, verifiedLegacyOwner: JellyfinLibraryScope? = nil) -> Bool {
        guard book.source == .jellyfin else { return false }
        if let theirServer = book.jellyfinServerId, theirServer != stableServerId {
            return false
        }
        if let theirUser = book.jellyfinUserId, theirUser != stableUserId {
            return false
        }
        if book.jellyfinServerId != nil, book.jellyfinUserId != nil {
            return true
        }
        guard let verifiedLegacyOwner, isSameAccount(as: verifiedLegacyOwner) else { return false }
        return urlMatches(book)
    }

    /// Rows matched by book / item ID may be refreshed and re-stamped only when owned (same rules as `owns`).
    public func mayAdopt(_ book: MangaItem, verifiedLegacyOwner: JellyfinLibraryScope? = nil) -> Bool {
        owns(book, verifiedLegacyOwner: verifiedLegacyOwner)
    }

    // MARK: - Book IDs

    /// Deterministic, filesystem-safe ID of the row for `itemId`, distinct per account. Files are named after it.
    public func canonicalBookId(forItemId itemId: String) -> String {
        let safeItem = Self.filesystemSafeItemToken(itemId)
        guard let serverId = stableServerId, let userId = stableUserId else { return "jf-\(safeItem)" }
        return "jf-\(JellyfinClient.shortDigest(of: "\(serverId)\u{1F}\(userId)"))-\(safeItem)"
    }

    /// `raw` itself when it consists of 1 ... 64 ASCII letters, digits, `_` or `-`; a 16-digit hex digest otherwise.
    static func filesystemSafeItemToken(_ raw: String) -> String {
        let isSafe = (1 ... 64).contains(raw.utf8.count) && raw.utf8.allSatisfy { byte in
            switch byte {
                case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                     UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"):
                    true
                default:
                    false
            }
        }
        return isSafe ? raw : JellyfinClient.shortDigest(of: raw)
    }

    // MARK: - Folder Cache

    /// Cache key of this account's folder listings; `nil` unless both IDs are known.
    var folderScopeKey: String? {
        guard let serverId = stableServerId, let userId = stableUserId else { return nil }
        return "\(serverId)\u{1F}\(userId)"
    }
}
