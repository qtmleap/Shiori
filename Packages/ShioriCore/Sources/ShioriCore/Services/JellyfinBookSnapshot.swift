import Foundation

/// Failures raised while assembling a complete, consistent Jellyfin Book snapshot.
public enum JellyfinSnapshotError: LocalizedError, Equatable {
    case missingTotalCount(startIndex: Int)
    case invalidTotalCount(Int)
    case totalCountChanged(expected: Int, actual: Int)
    case invalidItemID(startIndex: Int)
    case duplicateItemID(String)
    case nonBookItem(id: String)
    case oversizedPage(limit: Int, actual: Int)
    case unexpectedItems(total: Int)
    case incompleteSnapshot(expected: Int, received: Int)
    case sessionChanged
    case invalidPageSize

    public var errorDescription: String? {
        switch self {
            case .missingTotalCount:
                ShioriL10n.text("サーバー応答に総件数が含まれていません。")
            case .invalidTotalCount, .totalCountChanged, .unexpectedItems:
                ShioriL10n.text("取得中にライブラリが変更されたか、サーバー応答が不正です。もう一度お試しください。")
            case .invalidItemID, .duplicateItemID, .nonBookItem, .oversizedPage:
                ShioriL10n.text("サーバー応答に不正な項目が含まれています。")
            case let .incompleteSnapshot(expected, received):
                ShioriL10n.text("ライブラリを完全に取得できませんでした (\(received)/\(expected) 件)。")
            case .sessionChanged:
                ShioriL10n.text("取得中にサーバーのセッションが変更されました。")
            case .invalidPageSize:
                ShioriL10n.text("ページサイズが不正です。")
        }
    }
}

/// Identity of the authenticated session a snapshot is bound to.
public struct JellyfinSnapshotSessionKey: Equatable, Sendable {
    public let serverURL: String
    public let userId: String
    public let token: String

    public init(serverURL: String, userId: String, token: String) {
        self.serverURL = serverURL
        self.userId = userId
        self.token = token
    }
}

/// One page of a paged Book listing (transport-independent).
public struct JellyfinBookPage: Sendable {
    public let items: [JellyfinBaseItem]
    public let totalRecordCount: Int?

    public init(items: [JellyfinBaseItem], totalRecordCount: Int?) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }
}

/// Pure paging logic for a full recursive Book snapshot. Transport is injected so it can be unit tested.
public enum JellyfinBookSnapshot {
    public static let defaultPageSize = 100
    static let fields = "Overview,Path,DateCreated,UserData,Tags,Genres,People,ParentId,ProductionYear,PremiereDate"

    public static func pageQuery(startIndex: Int, limit: Int) -> [(String, String?)] {
        [
            ("Fields", fields),
            ("SortBy", "SortName"),
            ("SortOrder", "Ascending"),
            ("Recursive", "true"),
            ("IncludeItemTypes", "Book"),
            ("StartIndex", String(startIndex)),
            ("Limit", String(limit)),
            ("EnableTotalRecordCount", "true"),
        ]
    }

    /// Fetches every page until the confirmed total is reached.
    ///
    /// - Throws: `CancellationError` on cancellation, `JellyfinSnapshotError` for any partial,
    ///   unstable, duplicated, or stalled result. A confirmed total of zero returns an empty array.
    @MainActor
    public static func fetchAll(
        pageSize: Int = defaultPageSize,
        sessionKey: () -> JellyfinSnapshotSessionKey?,
        fetchPage: (_ startIndex: Int, _ limit: Int) async throws -> JellyfinBookPage,
    ) async throws -> [JellyfinBaseItem] {
        guard pageSize > 0 else { throw JellyfinSnapshotError.invalidPageSize }
        guard let initialKey = sessionKey() else { throw JellyfinError.notAuthenticated }

        var collected: [JellyfinBaseItem] = []
        var seen = Set<String>()
        var expectedTotal: Int?

        while true {
            try Task.checkCancellation()
            try ensureSession(initialKey, sessionKey)

            let startIndex = collected.count
            let page: JellyfinBookPage
            do {
                page = try await fetchPage(startIndex, pageSize)
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                throw error
            }
            try Task.checkCancellation()
            try ensureSession(initialKey, sessionKey)

            let total = try validate(page, startIndex: startIndex, pageSize: pageSize, expectedTotal: expectedTotal)
            expectedTotal = total
            if total == 0 {
                return []
            }
            try register(page.items, into: &seen, startIndex: startIndex)
            collected.append(contentsOf: page.items)

            if collected.count == total {
                return collected
            }
            if collected.count > total {
                throw JellyfinSnapshotError.totalCountChanged(expected: total, actual: collected.count)
            }
        }
    }

    /// Validates the page-level invariants and returns the confirmed total.
    private static func validate(
        _ page: JellyfinBookPage,
        startIndex: Int,
        pageSize: Int,
        expectedTotal: Int?,
    ) throws -> Int {
        guard let total = page.totalRecordCount else {
            throw JellyfinSnapshotError.missingTotalCount(startIndex: startIndex)
        }
        guard total >= 0 else { throw JellyfinSnapshotError.invalidTotalCount(total) }
        if let expectedTotal, expectedTotal != total {
            throw JellyfinSnapshotError.totalCountChanged(expected: expectedTotal, actual: total)
        }
        if total == 0 {
            guard page.items.isEmpty else { throw JellyfinSnapshotError.unexpectedItems(total: 0) }
            return 0
        }
        guard page.items.count <= pageSize else {
            throw JellyfinSnapshotError.oversizedPage(limit: pageSize, actual: page.items.count)
        }
        // An empty page before the total is reached would loop forever on the same StartIndex.
        guard !page.items.isEmpty else {
            throw JellyfinSnapshotError.incompleteSnapshot(expected: total, received: startIndex)
        }
        return total
    }

    private static func register(_ items: [JellyfinBaseItem], into seen: inout Set<String>, startIndex: Int) throws {
        for item in items {
            guard !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw JellyfinSnapshotError.invalidItemID(startIndex: startIndex)
            }
            // The query asks for Books only; explicit folders or other types mean the result is not a trustworthy Book snapshot.
            if item.isFolder == true || (item.type != nil && item.type != "Book") {
                throw JellyfinSnapshotError.nonBookItem(id: item.id)
            }
            guard seen.insert(item.id).inserted else { throw JellyfinSnapshotError.duplicateItemID(item.id) }
        }
    }

    @MainActor
    private static func ensureSession(
        _ initial: JellyfinSnapshotSessionKey,
        _ current: () -> JellyfinSnapshotSessionKey?,
    ) throws {
        guard current() == initial else { throw JellyfinSnapshotError.sessionChanged }
    }
}
