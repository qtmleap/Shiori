@testable import ShioriCore
import XCTest

/// Two people using the same server on one device never see, change or lose each other's library.
@MainActor
final class MultiAccountIsolationTests: LibrarySandboxTestCase {
    private let (alice, bob) = (scope("alice"), scope("bob"))

    func testTwoAccountsKeepSeparateLibrariesForIdenticalItems() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let first = await sync(store, ["1", "2"], as: alice)
        XCTAssertEqual([first.inserted, first.collisions], [2, 0])
        let aliceBook = try XCTUnwrap(store.book(id: alice.canonicalBookId(forItemId: "1")))
        store.toggleFavorite(bookId: aliceBook.id)
        store.updateReadingProgress(bookId: aliceBook.id, currentPage: 42, totalPages: 100)
        store.upsertBookmark(
            book: aliceBook, pageIndex: 3, totalPages: 100, chapterTitle: nil, note: "alice's", ribbonColor: .amber,
        )
        store.rebuildDerivedCachesNow()
        let revision = store.activeSessionRevision

        signIn(store, "bob")

        // Everything is switched by the time the login call returns.
        XCTAssertEqual(store.activeSessionRevision, revision + 1)
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertTrue(store.allSeriesGroups.isEmpty, "the previous account's groups were still served")
        XCTAssertTrue(store.bookmarks.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.continueReadingBooks.isEmpty)
        XCTAssertNil(store.activeBook(id: aliceBook.id))

        let second = await sync(store, ["1", "2"], as: bob)
        XCTAssertEqual([second.inserted, second.collisions, second.hidden], [2, 0, 0])
        XCTAssertEqual(Set(store.books.map(\.id)), Set(["1", "2"].map(bob.canonicalBookId)))
        XCTAssertEqual(store.books.filter(\.isFavorite).count, 0)
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.count, 4)

        signIn(store, "alice")
        let restored = try XCTUnwrap(store.activeBook(id: aliceBook.id))
        XCTAssertEqual(restored.currentPage, 42)
        XCTAssertTrue(restored.isFavorite)
        XCTAssertEqual(store.bookmarks(for: aliceBook.id).map(\.note), ["alice's"])
        XCTAssertEqual(store.history.map(\.bookId), [aliceBook.id])
        XCTAssertEqual(store.continueReadingBooks.map(\.id), [aliceBook.id])
        XCTAssertFalse(store.allSeriesGroups.isEmpty)
    }

    func testLaunchPublishesOnlyTheCurrentAccount() async throws {
        let sandbox = try makeSandbox()
        let mark = ShioriBookmark(bookId: "jf-1", bookTitle: "Book 1", pageIndex: 1, totalPages: 100)
        let entry = ReadingHistoryEntry(bookId: "jf-1", bookTitle: "Book 1", pageIndex: 1, totalPages: 100)
        try await sandbox.seed(.init(
            books: [Self.row("1", user: "alice"), Self.row("2", user: "bob"), MangaItem(id: "local", title: "Local")],
            bookmarks: [mark],
            history: [entry],
        ))
        let setup = sandbox.launch()
        signIn(setup, "bob")
        await setup.waitUntilLoaded()

        let store = await sandbox.launchAndLoad()

        XCTAssertEqual(Set(store.books.map(\.id)), ["jf-2", "local"])
        XCTAssertEqual(Set(store.allSeriesGroups.flatMap(\.bookIds)), ["jf-2", "local"])
        XCTAssertTrue(store.bookmarks.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(Array(store.inactiveAccountRemoteBooks.keys), ["jf-1"])

        // Signing in while the library is still loading decides what the load publishes.
        let racing = sandbox.launch()
        XCTAssertFalse(racing.isLoaded)
        signIn(racing, "alice")
        await racing.waitUntilLoaded()
        XCTAssertEqual(Set(racing.books.map(\.id)), ["jf-1", "local"])
        XCTAssertEqual(racing.bookmarks, [mark])
        XCTAssertEqual(racing.history.map(\.bookId), ["jf-1"])
    }

    func testHistoryLimitCountsOnlyTheVisibleAccount() async throws {
        let sandbox = try makeSandbox()
        let limit = ReadingStateStore.historyLimit
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var books: [MangaItem] = []
        var history: [ReadingHistoryEntry] = []
        // Alice read more recently, and enough to fill the whole list.
        for index in 0 ..< limit + 5 {
            books.append(Self.row(id: "a\(index)", itemId: "a\(index)", user: "alice"))
            history.append(.init(
                bookId: "a\(index)", bookTitle: "", pageIndex: 0, totalPages: 1, readAt: base.addingTimeInterval(Double(index)),
            ))
        }
        for index in 0 ..< 3 {
            books.append(Self.row(id: "b\(index)", itemId: "b\(index)", user: "bob"))
            history.append(.init(
                bookId: "b\(index)", bookTitle: "", pageIndex: 0, totalPages: 1,
                readAt: base.addingTimeInterval(-Double(index + 1)),
            ))
        }
        try await sandbox.seed(.init(books: books, history: history))
        let store = await sandbox.launchAndLoad()

        signIn(store, "bob")
        XCTAssertEqual(store.history.map(\.bookId), ["b0", "b1", "b2"])
        signIn(store, "alice")
        XCTAssertEqual(store.history.count, limit)
        XCTAssertTrue(store.history.allSatisfy { $0.bookId.hasPrefix("a") })
        signIn(store, "bob")
        XCTAssertEqual(store.history.map(\.bookId), ["b0", "b1", "b2"])
    }

    func testAnotherAccountsRowsAreReservedAndNeverOverwritten() async throws {
        let sandbox = try makeSandbox()
        // Alice's and a row of unknown origin occupy exactly the IDs Bob's items would get.
        let inactive = Self.row(id: bob.canonicalBookId(forItemId: "1"), itemId: "1", user: "alice")
        var ambiguous = Self.row(id: bob.canonicalBookId(forItemId: "2"), itemId: "2", user: "alice")
        ambiguous.jellyfinUserId = nil
        try await sandbox.seed(.init(books: [inactive, ambiguous]))
        let store = await sandbox.launchAndLoad()
        signIn(store, "bob")

        let summary = await sync(store, ["1", "2", "3"], as: bob)

        XCTAssertEqual([summary.collisions, summary.inserted], [2, 1])
        XCTAssertEqual(store.books.map(\.id), [bob.canonicalBookId(forItemId: "3")])
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted().books
        XCTAssertTrue(stored.contains(inactive))
        XCTAssertTrue(stored.contains(ambiguous))
    }

    func testSnapshotOfAnotherAccountIsRefused() async throws {
        let store = try await makeSandbox().launchAndLoad()
        signIn(store, "alice")
        let outcome = await store.applyJellyfinSnapshot([Self.remoteItem("1")], scope: bob)
        XCTAssertEqual(outcome, .sessionChanged)
        XCTAssertTrue(store.books.isEmpty)
    }

    // MARK: Rows without an account

    func testSingleAccountUpgradeAdoptsUnstampedRowsInPlace() async throws {
        let sandbox = try makeSandbox()
        var legacy = Self.row("1", file: "jf-1.epub")
        (legacy.currentPage, legacy.isFavorite, legacy.shelfIds) = (12, true, ["shelf-tsundoku"])
        try await sandbox.seed(.init(books: [legacy, Self.row("9", url: "http://elsewhere:8096")]))
        try sandbox.writeBookFile("jf-1.epub")
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertEqual(store.books.map(\.id), ["jf-1"])
        XCTAssertEqual(Array(store.ambiguousLegacyRemoteBooks.keys), ["jf-9"], "another server's row")

        let summary = await sync(store, ["1"], as: alice)

        XCTAssertEqual([summary.updated, summary.inserted], [1, 0])
        let adopted = try XCTUnwrap(store.activeBook(id: "jf-1"))
        XCTAssertEqual(adopted.jellyfinUserId, "alice")
        XCTAssertEqual(adopted.jellyfinServerId, "srv-1")
        XCTAssertEqual([adopted.currentPage, adopted.totalPages], [12, 100])
        XCTAssertEqual(adopted.localFileName, "jf-1.epub")
        XCTAssertEqual(adopted.shelfIds, ["shelf-tsundoku"])
    }

    func testUnstampedRowsBelongToTheFirstAccountForGood() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1")]))
        var store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertNotNil(store.activeBook(id: "jf-1"))

        // Not stamped yet, and not even a relaunch makes it available to someone else.
        for _ in 0 ..< 2 {
            signIn(store, "bob")
            XCTAssertNil(store.activeBook(id: "jf-1"))
            XCTAssertNotNil(store.ambiguousLegacyRemoteBooks["jf-1"])
            await sync(store, ["1"], as: bob)
            XCTAssertEqual(store.books.map(\.id), [bob.canonicalBookId(forItemId: "1")])
            await store.flushPendingWrites()
            store = await sandbox.launchAndLoad()
        }
        signIn(store, "alice")
        XCTAssertEqual(store.books.map(\.id), ["jf-1"])
    }

    func testUnstampedRowsOfASharedServerBelongToNobody() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1"), Self.row("2", user: "alice")]))
        let store = await sandbox.launchAndLoad()
        signIn(store, "bob")
        XCTAssertTrue(store.books.isEmpty)
        XCTAssertEqual(Array(store.ambiguousLegacyRemoteBooks.keys), ["jf-1"])
        XCTAssertEqual(Array(store.inactiveAccountRemoteBooks.keys), ["jf-2"])

        let book = Self.row("1")
        XCTAssertFalse(bob.owns(book), "ownership must be established explicitly")
        XCTAssertTrue(bob.owns(book, verifiedLegacyOwner: bob))
        XCTAssertFalse(bob.owns(book, verifiedLegacyOwner: alice))
        XCTAssertFalse(bob.owns(Self.row("1", serverId: "srv-2"), verifiedLegacyOwner: bob))
        XCTAssertFalse(bob.mayAdopt(Self.row("1", user: "alice"), verifiedLegacyOwner: bob))
    }

    // MARK: Outbox

    func testUnsentEditsOfOtherAccountsAreKeptUntilTheirOwnerReturns() async throws {
        let sandbox = try makeSandbox()
        let server = MockJellyfinServer(items: ["1": .init(), "2": .init()])
        addTeardownBlock { server.stop() }
        func edit(_ itemId: String, user: String) -> PendingRemoteMutation {
            PendingRemoteMutation(
                key: .init(serverId: "srv-1", userId: user, bookId: "jf-\(itemId)", field: .favorite),
                jellyfinItemId: itemId, generation: 1, updatedAt: Date(), favoriteValue: true,
            )
        }
        // The second edit claims to be Bob's although nobody knows whose book it is.
        let edits = [edit("1", user: "alice"), edit("2", user: "bob")]
        try await sandbox.seed(.init(
            books: [Self.row("1", user: "alice", url: server.url), Self.row("2", url: server.url)],
            pendingMutations: edits,
        ))
        let store = await sandbox.launchAndLoad()

        signIn(store, "bob", url: server.url)
        let result = await store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(), "skipped, neither sent nor dropped")
        XCTAssertTrue(server.calls.isEmpty)
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted().pendingMutations
        XCTAssertEqual(Set(stored), Set(edits))

        signIn(store, "alice", url: server.url)
        await store.flushPendingRemoteMutations()
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertEqual(server.item("2")?.isFavorite, false)
    }

    // MARK: Folder cache

    func testFolderListingsAreStoredPerAccount() async throws {
        let store = try await makeSandbox().launchAndLoad()
        signIn(store, "alice")
        store.cacheJellyfinFolder(parentId: "ROOT", items: [Self.remoteItem("private")])
        XCTAssertEqual(store.cachedJellyfinFolder(parentId: "ROOT").map(\.id), ["private"])

        signIn(store, "bob")
        XCTAssertTrue(store.cachedJellyfinFolder(parentId: "ROOT").isEmpty)
        store.cacheJellyfinFolder(parentId: "ROOT", items: [Self.remoteItem("bob's")])
        store.jellyfinClient.signOut()
        XCTAssertTrue(store.cachedJellyfinFolder(parentId: "ROOT").isEmpty)
        store.cacheJellyfinFolder(parentId: "ROOT", items: [Self.remoteItem("nobody's")])

        signIn(store, "alice")
        XCTAssertEqual(store.cachedJellyfinFolder(parentId: "ROOT").map(\.id), ["private"])
    }
}
