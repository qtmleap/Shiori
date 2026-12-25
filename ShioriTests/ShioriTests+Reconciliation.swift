@testable import Shiori
import ShioriCore
import XCTest

private let scope = JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: "http://jf.local:8096")

private func jfRow(
    _ itemId: String,
    title: String? = nil,
    currentPage: Int = 0,
    localFileName: String? = nil,
    shelfIds: [String] = [],
    serverId: String? = nil,
    userId: String? = nil,
    serverURL: String? = scope.serverURL,
    id: String? = nil,
) -> MangaItem {
    MangaItem(
        id: id ?? "jf-\(itemId)",
        title: title ?? "Book \(itemId)",
        seriesName: "Series \(itemId)",
        source: .jellyfin,
        jellyfinItemId: itemId,
        serverURL: serverURL,
        localFileName: localFileName,
        currentPage: currentPage,
        totalPages: currentPage > 0 ? 100 : 0,
        lastReadDate: currentPage > 0 ? Date(timeIntervalSince1970: 1_700_000_000) : nil,
        shelfIds: shelfIds,
        jellyfinServerId: serverId,
        jellyfinUserId: userId,
    )
}

private func remote(_ itemId: String, name: String? = nil, series: String? = nil) -> JellyfinBaseItem {
    JellyfinBaseItem(id: itemId, name: name ?? "Book \(itemId)", type: "Book", seriesName: series ?? "Series \(itemId)")
}

@MainActor
extension ShioriTests {
    private func makeReconcileStore(seed: [MangaItem], files: [String] = []) async -> LibraryStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiori-reconcile-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in files {
            FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data("x".utf8))
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(),
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
        )
        store.books = seed
        store.saveState()
        await store.flushPendingWrites()
        return store
    }

    /// Reads persisted rows through a fresh context (the shared main context may cache stale objects).
    private func persistedBook(_ store: LibraryStore, id: String) -> MangaItem? {
        guard let container = store.dataStore?.container else { return nil }
        return ShioriSwiftDataStore(container: container).fetchAllBooks().first { $0.id == id }
    }

    private func summary(_ outcome: JellyfinSyncOutcome, file: StaticString = #filePath, line: UInt = #line)
        -> JellyfinReconciliationSummary?
    {
        guard case let .completed(summary) = outcome else {
            XCTFail("expected completed, got \(outcome)", file: file, line: line)
            return nil
        }
        return summary
    }

    func testReconciliationRebuildsServerMetadataAndClearsStaleFields() async throws {
        var stale = jfRow("1", currentPage: 12, shelfIds: ["shelf-tsundoku"])
        stale.tags = ["old-tag"]
        stale.genres = ["old-genre"]
        stale.overview = "old overview"
        stale.jellyfinParentId = "parent-old"
        stale.primaryImageTag = "tag-old"
        stale.publicationYear = 1999
        stale.preferredDirection = .rtl
        let store = await makeReconcileStore(seed: [stale])

        let item = JellyfinBaseItem(
            id: "1",
            name: "Renamed 1",
            type: "Book",
            parentId: "parent-new",
            seriesName: "New Series",
            path: "/library/New Series/Renamed 1.cbz",
            genres: [],
        )
        let resultOutcome = await store.applyJellyfinSnapshot([item], scope: scope)
        let result = try XCTUnwrap(summary(resultOutcome))
        XCTAssertEqual(result.updated, 1)

        let live = try XCTUnwrap(store.book(id: "jf-1"))
        XCTAssertEqual(live.title, "Renamed 1")
        XCTAssertEqual(live.seriesName, "New Series")
        XCTAssertEqual(live.tags, [])
        XCTAssertEqual(live.genres, [])
        XCTAssertNil(live.overview)
        XCTAssertNil(live.primaryImageTag)
        XCTAssertNil(live.publicationYear)
        XCTAssertEqual(live.jellyfinParentId, "parent-new")
        XCTAssertEqual(live.fileExtension, "cbz")
        XCTAssertEqual(live.jellyfinServerId, "srv-1")
        XCTAssertEqual(live.jellyfinUserId, "user-1")
        // Local state survives the rebuild.
        XCTAssertEqual(live.currentPage, 12)
        XCTAssertEqual(live.totalPages, 100)
        XCTAssertNotNil(live.lastReadDate)
        XCTAssertEqual(live.shelfIds, ["shelf-tsundoku"])
        XCTAssertEqual(live.preferredDirection, .rtl)

        store.rebuildDerivedCachesNow()
        XCTAssertEqual(store.seriesBooks(named: BookDerived(book: live).seriesName).map(\.id), ["jf-1"])

        await store.flushPendingWrites()
        let persisted = persistedBook(store, id: "jf-1")
        XCTAssertEqual(persisted?.tags, [])
        XCTAssertEqual(persisted?.fileExtension, "cbz")
        XCTAssertEqual(persisted?.currentPage, 12)
    }

    func testReconciliationHidesMissingRowAndRevivesItWithProgressBookmarksAndHistory() async throws {
        let store = await makeReconcileStore(seed: [jfRow("1", shelfIds: ["shelf-tsundoku"]), jfRow("2")])
        store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
        let book = try XCTUnwrap(store.book(id: "jf-1"))
        store.upsertBookmark(book: book, pageIndex: 10, totalPages: 100, chapterTitle: nil, note: "keep", ribbonColor: .crimson)

        let firstOutcome = await store.applyJellyfinSnapshot([remote("2")], scope: scope)
        let first = try XCTUnwrap(summary(firstOutcome))
        XCTAssertEqual(first.hidden, 1)
        XCTAssertNil(store.book(id: "jf-1"))
        XCTAssertFalse(store.continueReadingBooks.contains { $0.id == "jf-1" })
        XCTAssertEqual(store.hiddenRemoteBook(id: "jf-1")?.currentPage, 10)
        XCTAssertNotNil(store.hiddenRemoteBook(id: "jf-1")?.remoteMissingSince)
        XCTAssertEqual(store.bookmarks(for: "jf-1").map(\.note), ["keep"])
        XCTAssertTrue(store.history.contains { $0.bookId == "jf-1" })

        await store.flushPendingWrites()
        let persistedHidden = persistedBook(store, id: "jf-1")
        XCTAssertNotNil(persistedHidden?.remoteMissingSince)
        XCTAssertEqual(persistedHidden?.currentPage, 10)
        let freshStore = store.dataStore.map { ShioriSwiftDataStore(container: $0.container) }
        XCTAssertEqual(freshStore?.fetchAllBookmarks().filter { $0.bookId == "jf-1" }.count, 1)

        let secondOutcome = await store.applyJellyfinSnapshot([remote("1"), remote("2")], scope: scope)
        let second = try XCTUnwrap(summary(secondOutcome))
        XCTAssertEqual(second.restored, 1)
        XCTAssertEqual(second.inserted, 0)
        let revived = try XCTUnwrap(store.book(id: "jf-1"))
        XCTAssertNil(revived.remoteMissingSince)
        XCTAssertEqual(revived.currentPage, 10)
        XCTAssertEqual(revived.shelfIds, ["shelf-tsundoku"])
        XCTAssertEqual(store.readingState(for: "jf-1").currentPage, 10)
        XCTAssertEqual(store.bookmarks(for: "jf-1").map(\.note), ["keep"])
        XCTAssertNil(store.hiddenRemoteBook(id: "jf-1"))
        XCTAssertTrue(store.continueReadingBooks.contains { $0.id == "jf-1" })

        await store.flushPendingWrites()
        let persistedRevived = persistedBook(store, id: "jf-1")
        XCTAssertNil(persistedRevived?.remoteMissingSince)
        XCTAssertEqual(persistedRevived?.currentPage, 10)
    }

    func testExplicitZeroSnapshotHidesOnlyOwnedRemoteOnlyRows() async throws {
        let local = MangaItem(id: "local-1", title: "Imported", source: .local, localFileName: "local-1.epub")
        let otherServer = jfRow("9", serverId: "srv-other", serverURL: "http://other:8096")
        let seed = [
            jfRow("1", currentPage: 3),
            jfRow("2", localFileName: "jf-2.epub"),
            jfRow("3"),
            local,
            otherServer,
        ]
        // jf-3 has a downloaded file on disk without a recorded `localFileName` (live protection check).
        let store = await makeReconcileStore(seed: seed, files: ["jf-2.epub", "jf-3.epub", "local-1.epub"])

        let resultOutcome = await store.applyJellyfinSnapshot([], scope: scope)
        let result = try XCTUnwrap(summary(resultOutcome))
        XCTAssertEqual(result.remoteCount, 0)
        XCTAssertEqual(result.hidden, 1)
        XCTAssertEqual(result.keptLocal, 1)
        XCTAssertNil(store.book(id: "jf-1"))
        XCTAssertNotNil(store.book(id: "jf-2"))
        XCTAssertNotNil(store.book(id: "jf-3"))
        XCTAssertNotNil(store.book(id: "local-1"))
        XCTAssertEqual(store.book(id: "jf-9"), otherServer)
        XCTAssertFalse(store.lastSyncFailed)
        XCTAssertTrue(store.continueReadingBooks.isEmpty)

        await store.waitForDerivedCaches()
        XCTAssertFalse(store.allSeriesGroups.contains { $0.bookIds.contains("jf-1") })

        // Everything hidden: the catalog empties, and the next non-empty snapshot brings it back.
        let onlyRemote = await makeReconcileStore(seed: [jfRow("1"), jfRow("2")])
        _ = await onlyRemote.applyJellyfinSnapshot([], scope: scope)
        XCTAssertTrue(onlyRemote.books.isEmpty)
        await onlyRemote.waitForDerivedCaches()
        XCTAssertTrue(onlyRemote.allSeriesGroups.isEmpty)
        let backOutcome = await onlyRemote.applyJellyfinSnapshot([remote("2")], scope: scope)
        let back = try XCTUnwrap(summary(backOutcome))
        XCTAssertEqual(back.restored, 1)
        XCTAssertEqual(onlyRemote.books.map(\.id), ["jf-2"])
    }

    func testReconciliationInsertsNewItemsAndSkipsIdCollisions() async throws {
        // Rows we must not touch, sitting on the IDs this account would give items 7 and 8.
        let squatterId = scope.canonicalBookId(forItemId: "7")
        let localSameId = MangaItem(id: squatterId, title: "Local squatter", source: .local, localFileName: "x.epub")
        let otherServer = jfRow(
            "8", serverId: "srv-other", userId: "user-1", serverURL: "http://other:8096",
            id: scope.canonicalBookId(forItemId: "8"),
        )
        let store = await makeReconcileStore(seed: [localSameId, otherServer])

        let snapshot = [remote("7", name: "Remote 7"), remote("8", name: "Remote 8"), remote("5"), remote("5")]
        let resultOutcome = await store.applyJellyfinSnapshot(snapshot, scope: scope)
        let result = try XCTUnwrap(summary(resultOutcome))
        XCTAssertEqual(result.collisions, 3)
        XCTAssertEqual(result.inserted, 1)
        XCTAssertEqual(store.book(id: squatterId), localSameId)
        XCTAssertEqual(store.book(id: otherServer.id), otherServer)
        let insertedId = scope.canonicalBookId(forItemId: "5")
        XCTAssertNotEqual(insertedId, "jf-5", "IDs are distinct per account")
        let inserted = try XCTUnwrap(store.book(id: insertedId))
        XCTAssertEqual(inserted.source, .jellyfin)
        XCTAssertEqual(inserted.jellyfinServerId, "srv-1")
        XCTAssertEqual(inserted.jellyfinUserId, "user-1")
        XCTAssertEqual(inserted.serverURL, scope.serverURL)
        XCTAssertEqual(store.books.filter { $0.jellyfinItemId == "5" }.count, 1)
    }

    func testSessionChangeAndCancellationLeaveLibraryUntouched() async {
        let seed = [jfRow("1"), jfRow("2")]
        let store = await makeReconcileStore(seed: seed)

        let changed = await store.applyJellyfinSnapshot([remote("2", name: "Renamed")], scope: scope) { false }
        XCTAssertEqual(changed, .sessionChanged)
        XCTAssertEqual(store.books, seed)
        XCTAssertTrue(store.hiddenRemoteBooks.isEmpty)
        XCTAssertTrue(store.lastSyncFailed)

        let task = Task { await store.applyJellyfinSnapshot([], scope: scope) }
        task.cancel()
        let cancelled = await task.value
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(store.books, seed)
        XCTAssertTrue(store.hiddenRemoteBooks.isEmpty)
        XCTAssertFalse(store.isSyncingJellyfin)
    }

    func testLiveReadingOnHiddenRowKeepsProgressLiveStateAndHistory() async throws {
        let store = await makeReconcileStore(seed: [jfRow("1", currentPage: 4)])
        _ = await store.applyJellyfinSnapshot([], scope: scope)
        XCTAssertNil(store.book(id: "jf-1"))

        // A reader that still has the book open keeps writing progress.
        store.updateReadingProgress(bookId: "jf-1", currentPage: 20, totalPages: 100)
        XCTAssertEqual(store.hiddenRemoteBook(id: "jf-1")?.currentPage, 20)
        XCTAssertEqual(store.readingState(for: "jf-1").currentPage, 20)
        XCTAssertEqual(store.history.first?.bookId, "jf-1")
        XCTAssertEqual(store.history.first?.pageIndex, 20)
        XCTAssertFalse(store.continueReadingBooks.contains { $0.id == "jf-1" })

        await store.flushPendingWrites()
        let persisted = persistedBook(store, id: "jf-1")
        XCTAssertEqual(persisted?.currentPage, 20)
        XCTAssertNotNil(persisted?.remoteMissingSince)
        let container = try XCTUnwrap(store.dataStore?.container)
        let persistedHistory = ShioriSwiftDataStore(container: container).fetchAllHistory().first { $0.bookId == "jf-1" }
        XCTAssertEqual(persistedHistory?.pageIndex, 20)

        let outcome = await store.applyJellyfinSnapshot([remote("1")], scope: scope)
        XCTAssertEqual(summary(outcome)?.restored, 1)
        XCTAssertEqual(store.book(id: "jf-1")?.currentPage, 20)
        XCTAssertEqual(store.readingState(for: "jf-1").currentPage, 20)
        XCTAssertEqual(store.history.first?.bookId, "jf-1")
        XCTAssertEqual(store.history.first?.pageIndex, 20)
        XCTAssertEqual(store.continueReadingBooks.first?.id, "jf-1")
    }

    func testAccountServerAndLegacyURLMismatchesAreNeverTouched() async throws {
        let otherAccount = jfRow("4", serverId: "srv-1", userId: "user-2")
        let reidentifiedServer = jfRow("3", serverId: "srv-old", userId: "user-1")
        let legacyElsewhere = jfRow("6", serverURL: "http://elsewhere:8096")
        let legacyHere = jfRow("7")
        let mine = jfRow("8", serverId: "srv-1", userId: "user-1")
        let store = await makeReconcileStore(seed: [otherAccount, reidentifiedServer, legacyElsewhere, legacyHere, mine])

        XCTAssertFalse(scope.owns(otherAccount))
        XCTAssertFalse(scope.owns(reidentifiedServer))
        XCTAssertFalse(scope.owns(legacyElsewhere))
        XCTAssertFalse(scope.owns(legacyHere), "An unstamped row does not say whose it is")
        XCTAssertTrue(scope.owns(legacyHere, verifiedLegacyOwner: scope))
        XCTAssertFalse(scope.owns(legacyElsewhere, verifiedLegacyOwner: scope))
        XCTAssertTrue(scope.owns(mine))

        // Another user used this server, so the unstamped row is ambiguous: only the stamped row is ours.
        let zeroOutcome = await store.applyJellyfinSnapshot([], scope: scope)
        let zero = try XCTUnwrap(summary(zeroOutcome))
        XCTAssertEqual(zero.hidden, 1)
        XCTAssertEqual(Set(store.books.map(\.id)), ["jf-4", "jf-3", "jf-6", "jf-7"])
        XCTAssertNotNil(store.hiddenRemoteBook(id: "jf-8"))

        // Foreign and ambiguous rows are never overwritten; their items get this account's own rows.
        let snapshot = ["4", "3", "6", "7", "8"].map { remote($0, name: "Remote \($0)") }
        let fullOutcome = await store.applyJellyfinSnapshot(snapshot, scope: scope)
        let full = try XCTUnwrap(summary(fullOutcome))
        XCTAssertEqual(full.collisions, 0)
        XCTAssertEqual(full.inserted, 4)
        XCTAssertEqual(full.restored, 1)
        XCTAssertEqual(store.book(id: "jf-4"), otherAccount)
        XCTAssertEqual(store.book(id: "jf-3"), reidentifiedServer)
        XCTAssertEqual(store.book(id: "jf-6"), legacyElsewhere)
        XCTAssertEqual(store.book(id: "jf-7"), legacyHere)
        XCTAssertEqual(store.book(id: "jf-8")?.title, "Remote 8")
        XCTAssertEqual(store.book(id: scope.canonicalBookId(forItemId: "7"))?.title, "Remote 7")

        await store.flushPendingWrites()
        XCTAssertNil(persistedBook(store, id: "jf-7")?.jellyfinUserId)
        XCTAssertEqual(persistedBook(store, id: "jf-4")?.jellyfinUserId, "user-2")
    }

    func testSoleAccountAdoptsAndStampsItsUnstampedRow() async throws {
        let store = await makeReconcileStore(seed: [jfRow("7", currentPage: 3)])
        let outcome = await store.applyJellyfinSnapshot([remote("7", name: "Remote 7")], scope: scope)
        let result = try XCTUnwrap(summary(outcome))
        XCTAssertEqual(result.inserted, 0)
        XCTAssertEqual(result.updated, 1)
        let adopted = try XCTUnwrap(store.book(id: "jf-7"), "Keeps its ID, so files and bookmarks stay attached")
        XCTAssertEqual(adopted.title, "Remote 7")
        XCTAssertEqual(adopted.currentPage, 3)
        XCTAssertEqual(adopted.jellyfinServerId, "srv-1")
        XCTAssertEqual(adopted.jellyfinUserId, "user-1")

        await store.flushPendingWrites()
        XCTAssertEqual(persistedBook(store, id: "jf-7")?.jellyfinUserId, "user-1")
    }

    func testPlannerPrefersCanonicalIdAndPicksDeterministicJellyfinIdWinner() {
        func legacy(_ id: String, jellyfinItemId: String) -> MangaItem {
            MangaItem(id: id, title: id, source: .jellyfin, jellyfinItemId: jellyfinItemId, serverURL: scope.serverURL)
        }
        let legacyB = legacy("b-legacy", jellyfinItemId: "5")
        let legacyA = legacy("a-legacy", jellyfinItemId: "5")
        let canonicalId = scope.canonicalBookId(forItemId: "6")
        let canonical = jfRow("6", serverId: "srv-1", userId: "user-1", id: canonicalId)
        let shadow = legacy("z-shadow", jellyfinItemId: "6")

        func plan(verifiedLegacyOwner: JellyfinLibraryScope?) -> JellyfinReconciliationPlan {
            LibrarySyncPlanner.reconcile(
                active: [legacyB, legacyA, canonical, shadow],
                hidden: [],
                remote: [remote("5"), remote("6")],
                scope: scope,
                verifiedLegacyOwner: verifiedLegacyOwner,
            )
        }

        let owned = plan(verifiedLegacyOwner: scope)
        XCTAssertEqual(Set(owned.updates.map(\.bookId)), ["a-legacy", canonicalId])
        XCTAssertEqual(Set(owned.hideCandidates), ["b-legacy", "z-shadow"])
        XCTAssertTrue(owned.insertions.isEmpty)
        XCTAssertTrue(owned.collisions.isEmpty)

        let unverified = plan(verifiedLegacyOwner: nil)
        XCTAssertEqual(unverified.updates.map(\.bookId), [canonicalId], "Unstamped rows are nobody's")
        XCTAssertTrue(unverified.hideCandidates.isEmpty)
        XCTAssertEqual(unverified.insertions.map(\.0.id), [scope.canonicalBookId(forItemId: "5")])
    }
}
