@testable import Shiori
import ShioriCore
import XCTest

private let session = JellyfinServerSession(
    serverURL: "http://jf.local:8096",
    serverName: "Home",
    serverId: "srv-1",
    userId: "user-1",
    username: "reader",
    deviceId: "dev-1",
)

private func pushRow(
    itemId: String? = "42",
    source: BookSource = .jellyfin,
    serverId: String? = "srv-1",
    userId: String? = "user-1",
    serverURL: String? = "http://jf.local:8096",
    hidden: Bool = false,
) -> MangaItem {
    MangaItem(
        id: "jf-\(itemId ?? "x")",
        title: "Book",
        source: source,
        jellyfinItemId: itemId,
        serverURL: serverURL,
        jellyfinServerId: serverId,
        jellyfinUserId: userId,
        remoteMissingSince: hidden ? Date() : nil,
    )
}

@MainActor
extension ShioriTests {
    func testJellyfinPushRequiresVerifiedOwnershipByCurrentAccount() {
        XCTAssertEqual(LibraryStore.jellyfinPushItemId(for: pushRow(), session: session), "42")
        // A stamped row stays owned when only the reachable URL changed.
        XCTAssertEqual(LibraryStore.jellyfinPushItemId(for: pushRow(serverURL: "https://jf.example"), session: session), "42")

        // Never pushed: other account / server, unstamped legacy rows (even on the same URL), hidden rows,
        // non-Jellyfin rows, missing item IDs, or no session.
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(userId: "user-2"), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(serverId: "srv-other"), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(userId: nil), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(serverId: nil), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(serverId: nil, userId: nil), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(hidden: true), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(source: .local), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(source: .sample), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(itemId: nil), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(itemId: "  "), session: session))
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(), session: nil))

        // Switching to another account on the same server revokes push rights for the old account's rows.
        var otherAccount = session
        otherAccount.userId = "user-2"
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(), session: otherAccount))
        XCTAssertEqual(LibraryStore.jellyfinPushItemId(for: pushRow(userId: "user-2"), session: otherAccount), "42")

        // A server whose ID is blank can never verify ownership.
        var blankServer = session
        blankServer.serverId = " "
        XCTAssertNil(LibraryStore.jellyfinPushItemId(for: pushRow(serverId: " "), session: blankServer))
    }

    func testUnownedBooksStillUpdateLocallyWithoutRemotePush() {
        let store = LibraryStore(jellyfinClient: JellyfinClient(), downloadManager: DownloadManager(), inMemoryStore: true)
        let foreign = pushRow(userId: "user-2")
        store.books = [foreign]

        store.updateReadingProgress(bookId: foreign.id, currentPage: 9, totalPages: 50)
        XCTAssertEqual(store.book(id: foreign.id)?.currentPage, 9)
        XCTAssertEqual(store.readingState(for: foreign.id).currentPage, 9)
        XCTAssertEqual(store.history.first?.bookId, foreign.id)

        store.toggleFavorite(bookId: foreign.id)
        XCTAssertEqual(store.book(id: foreign.id)?.isFavorite, true)
        XCTAssertEqual(store.readingState(for: foreign.id).isFavorite, true)
    }
}
