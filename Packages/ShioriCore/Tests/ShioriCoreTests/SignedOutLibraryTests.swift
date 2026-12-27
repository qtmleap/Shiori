@testable import ShioriCore
import XCTest

/// What stays visible, and what stays stored, once nobody is signed in.
@MainActor
final class SignedOutLibraryTests: LibrarySandboxTestCase {
    private let (alice, bob) = (scope("alice"), scope("bob"))
    private let local = MangaItem(id: "local", title: "Local")

    private func visible(_ store: LibraryStore) -> Set<String> {
        Set(store.books.map(\.id))
    }

    // MARK: Never asked

    func testUndecidedInstallShowsRemoteBooksOnlyWhenTheyCanBelongToOneAccount() async throws {
        struct Install {
            let name: String
            let rows: [MangaItem]
            let visible: Set<String>
        }
        let (hers, legacy) = (Self.row("1", user: "alice"), Self.row("2"))
        let foreign = Self.row("2", url: "http://other")
        let table = [
            Install(name: "one account", rows: [hers, Self.row("2", user: "alice")], visible: ["jf-1", "jf-2"]),
            Install(name: "two accounts", rows: [hers, Self.row("2", user: "bob")], visible: []),
            Install(name: "two servers", rows: [hers, Self.row("2", user: "alice", serverId: "srv-2")], visible: []),
            Install(name: "unstamped, one server", rows: [Self.row("1"), legacy], visible: ["jf-1", "jf-2"]),
            Install(name: "unstamped, two servers", rows: [Self.row("1"), foreign], visible: []),
            Install(name: "one account and its legacy rows", rows: [hers, legacy], visible: ["jf-1", "jf-2"]),
            Install(name: "one account and foreign legacy rows", rows: [hers, foreign], visible: ["jf-1"]),
        ]
        for install in table {
            let (name, rows) = (install.name, install.rows)
            let sandbox = try makeSandbox()
            try await sandbox.seed(.init(books: rows + [local]))
            // Only what is downloaded is offered at all (see `RetainedDownloadsTests`).
            for row in rows {
                try sandbox.writeBookFile("\(row.id).epub")
            }
            let store = await sandbox.launchAndLoad()
            XCTAssertEqual(visible(store), install.visible.union(["local"]), name)
            await store.flushPendingWrites()
            let stored = try await sandbox.persisted().books
            XCTAssertEqual(Set(stored.map(\.id)), Set(rows.map(\.id) + ["local"]), "\(name): everything stays stored")
        }
    }

    // MARK: Signing out

    func testPlainSignOutHidesAllRemoteBooks() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1", user: "alice"), local]))
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertEqual(visible(store), ["jf-1", "local"])

        store.jellyfinClient.signOut()

        XCTAssertEqual(visible(store), ["local"])
        let relaunched = await sandbox.launchAndLoad()
        XCTAssertEqual(visible(relaunched), ["local"])
    }

    func testKeepingDownloadsRetainsExactlyThatAccount() async throws {
        let sandbox = try makeSandbox()
        var missing = Self.row("3", user: "alice")
        missing.remoteMissingSince = Date(timeIntervalSince1970: 1_700_000_000)
        try await sandbox.seed(.init(
            books: [Self.row("1", user: "alice", file: "jf-1.epub"), Self.row("2", user: "bob"), missing, local],
        ))
        try sandbox.writeBookFile("jf-1.epub")
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let clears = sandbox.coverMemoryClears

        store.signOutKeepingDownloads()

        XCTAssertFalse(store.jellyfinClient.isConnected)
        XCTAssertGreaterThan(sandbox.coverMemoryClears, clears)
        for library in await [store, sandbox.launchAndLoad()] {
            XCTAssertEqual(visible(library), ["jf-1", "local"])
            XCTAssertEqual(Array(library.hiddenRemoteBooks.keys), ["jf-3"])
            XCTAssertEqual(Array(library.inactiveAccountRemoteBooks.keys), ["jf-2"])
        }
        XCTAssertEqual(try sandbox.bookFiles(), ["jf-1.epub"])

        // The exception ends with the next login.
        signIn(store, "bob")
        XCTAssertEqual(visible(store), ["jf-2", "local"])
        store.jellyfinClient.signOut()
        XCTAssertEqual(visible(store), ["local"])
    }

    func testClearingRemoteDataDeletesOnlyTheActiveAccount() async throws {
        let sandbox = try makeSandbox()
        var missing = Self.row("3", user: "alice")
        missing.remoteMissingSince = Date()
        let books = [
            Self.row("1", user: "alice", file: "jf-1.epub"), missing, Self.row("4"),
            Self.row("2", user: "bob", file: "jf-2.epub"),
            Self.row("5", url: "http://other"), local,
        ]
        // Settles whose the unstamped row is while Bob's are not known yet.
        try await sandbox.seed(.init(books: [Self.row("4")]))
        let first = await sandbox.launchAndLoad()
        signIn(first, "alice")
        try await sandbox.seed(.init(
            books: books,
            bookmarks: books.map { ShioriBookmark(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
            history: books.map { ReadingHistoryEntry(bookId: $0.id, bookTitle: "", pageIndex: 0, totalPages: 1) },
            pendingMutations: [("1", "alice"), ("gone", "alice"), ("2", "bob")].map { itemId, user in
                PendingRemoteMutation(
                    key: .init(serverId: "srv-1", userId: user, bookId: "jf-\(itemId)", field: .favorite),
                    jellyfinItemId: itemId, generation: 1, updatedAt: Date(), favoriteValue: true,
                )
            },
        ))
        for name in ["jf-1.epub", "jf-2.epub"] {
            try sandbox.writeBookFile(name)
        }
        let store = await sandbox.launchAndLoad()
        store.cacheJellyfinFolder(parentId: "ROOT", items: [Self.remoteItem("folder")])
        XCTAssertEqual(visible(store), ["jf-1", "jf-4", "local"])

        try await store.signOutAndClearRemoteAccountData()

        XCTAssertFalse(store.jellyfinClient.isConnected)
        XCTAssertTrue(sandbox.credentials.values.isEmpty)
        XCTAssertEqual(visible(store), ["local"])
        XCTAssertTrue(store.hiddenRemoteBooks.isEmpty)
        let stored = try await sandbox.persisted()
        let kept: Set = ["jf-2", "jf-5", "local"]
        XCTAssertEqual(Set(stored.books.map(\.id)), kept)
        XCTAssertEqual(Set(stored.bookmarks.map(\.bookId)), kept)
        XCTAssertEqual(Set(stored.history.map(\.bookId)), kept)
        XCTAssertEqual(stored.pendingMutations.map(\.key.userId), ["bob"])
        try await waitUntil { try sandbox.bookFiles() == ["jf-2.epub"] }
        signIn(store, "alice")
        XCTAssertTrue(store.cachedJellyfinFolder(parentId: "ROOT").isEmpty)
        XCTAssertEqual(visible(store), ["local"])
    }

    func testClearingReportsThatNothingCouldBeSaved() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1", user: "alice")]))
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        await store.flushPendingWrites()
        await store.writer?.persistenceActor().injectFaults(.save)
        do {
            try await store.signOutAndClearRemoteAccountData()
            XCTFail("the failed deletion was hidden")
        } catch {}
        XCTAssertFalse(store.jellyfinClient.isConnected)
        XCTAssertTrue(store.books.isEmpty)
    }

    // MARK: Observers and IDs

    func testObserversRunInsideEverySessionChange() throws {
        let client = JellyfinClient(restorePersistedSession: false)
        var seen: [String?] = []
        let first = client.addSessionChangeObserver { seen.append(client.session?.userId) }
        let session = JellyfinServerSession(
            serverURL: Self.serverURL, serverName: "", serverId: "srv-1", userId: "alice", username: "", deviceId: "",
        )
        try client.saveSession(session, token: "t")
        XCTAssertEqual(seen, ["alice"])
        client.signOut()
        XCTAssertEqual(seen, ["alice", nil])
        client.removeSessionChangeObserver(first)
        try client.saveSession(session, token: "t")
        XCTAssertEqual(seen.count, 2)
    }

    func testRebindingAnUnchangedSessionDoesNothing() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        let (revision, resets) = (store.activeSessionRevision, sandbox.coverResets)
        store.rebindToCurrentSession()
        XCTAssertEqual([store.activeSessionRevision, sandbox.coverResets], [revision, resets])
    }

    func testCanonicalBookIdsAreAccountSpecificAndSafeFileNames() {
        let id = alice.canonicalBookId(forItemId: "0123456789abcdef")
        XCTAssertEqual(id, alice.canonicalBookId(forItemId: "0123456789abcdef"), "stable")
        XCTAssertNotNil(id.wholeMatch(of: #/jf-[0-9a-f]{16}-0123456789abcdef/#), id)
        XCTAssertNotEqual(id, bob.canonicalBookId(forItemId: "0123456789abcdef"))
        XCTAssertNotEqual(id, Self.scope("alice", serverId: "srv-2").canonicalBookId(forItemId: "0123456789abcdef"))
        XCTAssertEqual(id, Self.scope("alice", url: "https://new").canonicalBookId(forItemId: "0123456789abcdef"))

        let unsafe = ["../../etc/passwd", "a/b", "..", ".", "", "a b", "本", "a\u{0}b", "a.b", String(repeating: "x", count: 65)]
        for item in unsafe {
            for scope in [alice, JellyfinLibraryScope(serverId: "", userId: "", serverURL: "")] {
                let id = scope.canonicalBookId(forItemId: item)
                XCTAssertNotNil(id.wholeMatch(of: #/jf-([0-9a-f]{16}-)?[0-9a-f]{16}/#), "\(item.debugDescription) → \(id)")
            }
        }
        XCTAssertEqual(Set(unsafe.map(alice.canonicalBookId)).count, unsafe.count)
    }

    func testServerWithoutAnIdGetsAStableOne() {
        func resolve(_ auth: String?, _ info: String?, _ url: String = "http://Host:8096/") -> String {
            JellyfinClient.resolvedServerId(authServerId: auth, publicInfoId: info, serverURL: url)
        }
        XCTAssertEqual(resolve(" auth ", "info"), "auth")
        XCTAssertEqual(resolve(" ", "info"), "info")
        XCTAssertEqual(resolve(nil, nil), resolve("", " ", "http://host:8096"))
        XCTAssertNotNil(resolve(nil, nil).wholeMatch(of: #/url-[0-9a-f]{16}/#))
        XCTAssertNotEqual(resolve(nil, nil), resolve(nil, nil, "http://other"))
    }
}
