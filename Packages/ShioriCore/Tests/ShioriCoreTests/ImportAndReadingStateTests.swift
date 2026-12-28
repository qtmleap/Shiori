@testable import ShioriCore
import XCTest

extension ShioriPersistenceActor {
    /// Occupies the actor's own queue, so everything behind it (such as the launch load) waits for `release`.
    fileprivate func block(reached: AsyncStream<Void>.Continuation, until release: DispatchSemaphore) {
        reached.finish()
        _ = release.wait(timeout: .now() + 30)
    }
}

@MainActor
final class LocalImportTests: MockDeviceTestCase {
    private func filesOnDisk(_ store: LibraryStore) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.downloadManager.booksDirectory.path).sorted()
    }

    private func epub(named name: String, title: String?) throws -> URL {
        try writeArchive([
            EPUBFixtures.container(),
            EPUBFixtures.opf(
                metadata: title.map { "<dc:title>\($0)</dc:title><dc:creator>Writer</dc:creator>" } ?? "",
                manifest: EPUBFixtures.item("p1", "p1.xhtml"),
                spine: "<itemref idref=\"p1\"/>",
            ),
            EPUBFixtures.page("OEBPS/p1.xhtml", "<p>Text</p>"),
        ], named: name)
    }

    private func cbz(named name: String) throws -> URL {
        try writeArchive([EPUBFixtures.image("1.png"), EPUBFixtures.image("2.png")], named: name)
    }

    func testEPUBTitleComesFromMetadataThenFileName() async throws {
        let device = try await makeDevice(makeServer([:]))
        let table = [
            ("file.epub", "Real Title", "Real Title"),
            ("Untitled Novel.epub", nil, "Untitled Novel"),
            ("Blank Novel.epub", " \n ", "Blank Novel"),
        ]
        for (file, metadata, expected) in table {
            let item = try await device.store.importLocalEPUB(from: epub(named: file, title: metadata))
            XCTAssertEqual(item.title, expected)
            XCTAssertEqual(item.source, .local)
            XCTAssertEqual(item.totalPages, 1)
        }
    }

    func testCBZUsesTheOriginalFileNameForTitleSeriesAndVolume() async throws {
        let device = try await makeDevice(makeServer([:]))
        let item = try await device.store.importLocalEPUB(from: cbz(named: "よつばと 第3巻.CBZ"))

        XCTAssertEqual(item.title, "よつばと 第3巻")
        XCTAssertEqual(item.seriesName, "よつばと")
        XCTAssertEqual(item.volumeNumber, 3)
        XCTAssertEqual(item.fileExtension, "cbz")
        XCTAssertEqual(item.totalPages, 2)
        // The copy still gets a unique name of its own.
        XCTAssertEqual(try filesOnDisk(device.store), ["\(item.id).cbz"])

        await device.store.flushPendingWrites()
        XCTAssertEqual(device.persistedBook(item.id)?.title, "よつばと 第3巻")
        device.restart()
        await device.store.waitUntilLoaded()
        XCTAssertEqual(device.store.book(id: item.id)?.title, "よつばと 第3巻")
    }

    func testFailedImportLeavesNothingBehind() async throws {
        let device = try await makeDevice(makeServer([:]))
        let existing = try await device.store.importLocalEPUB(from: cbz(named: "Existing.cbz"))
        let garbage = try cbz(named: "Garbage.epub")
        try Data("not a zip".utf8).write(to: garbage)
        let failures: [(url: URL, error: EPUBParserError)] = try [
            (garbage, .unreadableArchive),
            (writeArchive([EPUBFixtures.text("readme.txt", "no pages")], named: "Empty.cbz"), .emptyBook),
            (writeArchive([EPUBFixtures.container()], named: "Broken.epub"), .missingOPF),
        ]
        for (url, expected) in failures {
            do {
                _ = try await device.store.importLocalEPUB(from: url)
                XCTFail("imported \(url.lastPathComponent)")
            } catch {
                XCTAssertEqual(error as? EPUBParserError, expected)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the user's own file must stay")
        }

        XCTAssertEqual(try filesOnDisk(device.store), [existing.localFileName])
        XCTAssertEqual(device.store.books.map(\.id), [existing.id])
        await device.store.flushPendingWrites()
        XCTAssertEqual(ShioriSwiftDataStore(container: device.container).fetchAllBooks().map(\.id), [existing.id])
    }

    /// "Open in Shiori" can deliver a file while the stored library is still being read.
    func testImportDuringTheLaunchLoadSurvivesIt() async throws {
        let stored = MangaItem(id: "stored", title: "Stored")
        let device = try await makeDevice(makeServer([:]), books: [stored])
        let store = device.store
        // Back to the state of a launch whose load has not read anything yet, held there by a busy database.
        store.books = []
        store.catalog.isLoaded = false
        let writer = try XCTUnwrap(store.writer)
        // Keeps the import's own row out of the snapshot being loaded.
        writer.coalescingDelayNanoseconds = 60_000_000_000
        let actor = await writer.persistenceActor()
        let reached = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let blocked = Task.detached { await actor.block(reached: reached.continuation, until: release) }
        for await _ in reached.stream {}
        let load = Task { await store.loadPersistedState() }

        let imported = try await store.importLocalEPUB(from: cbz(named: "Early.cbz"))
        XCTAssertFalse(store.isLoaded, "the import has to finish before the load does")
        XCTAssertEqual(store.books.map(\.id), [imported.id])

        release.signal()
        await blocked.value
        await load.value
        XCTAssertTrue(store.isLoaded)
        XCTAssertEqual(store.books.map(\.title), ["Early", "Stored"])
        XCTAssertEqual(store.readingState(for: imported.id).totalPages, 2)

        await store.flushPendingWrites()
        device.restart()
        await device.store.waitUntilLoaded()
        XCTAssertEqual(Set(device.store.books.map(\.id)), [imported.id, "stored"])
    }
}

@MainActor
final class ReadingStatePersistenceTests: MockDeviceTestCase {
    private func book(_ id: String, shelves: [String] = []) -> MangaItem {
        MangaItem(id: id, title: "Book \(id)", totalPages: 50, shelfIds: shelves)
    }

    private func mark(_ store: LibraryStore, _ id: String, page: Int, _ color: BookmarkRibbonColor, note: String = "") throws {
        try store.upsertBookmark(
            book: XCTUnwrap(store.book(id: id)),
            pageIndex: page,
            totalPages: 50,
            chapterTitle: nil,
            note: note,
            ribbonColor: color,
        )
    }

    private func relaunch(_ device: MockDevice) async -> LibraryStore {
        await device.store.flushPendingWrites()
        device.restart()
        await device.store.waitUntilLoaded()
        return device.store
    }

    // MARK: Bookmarks

    func testBookmarkingAPageAgainEditsTheSameBookmark() async throws {
        let device = try await makeDevice(makeServer([:]), books: [book("a"), book("b")])
        try mark(device.store, "a", page: 7, .crimson, note: "first")
        try mark(device.store, "b", page: 7, .matcha)
        let original = try XCTUnwrap(device.store.bookmark(for: "a", pageIndex: 7))
        try mark(device.store, "a", page: 7, .indigo, note: "second")

        for store in await [device.store, relaunch(device)] {
            XCTAssertEqual(store.bookmarks.count, 2)
            let edited = try XCTUnwrap(store.bookmark(for: "a", pageIndex: 7))
            XCTAssertEqual(edited.id, original.id)
            XCTAssertEqual(edited.createdAt, original.createdAt)
            XCTAssertEqual(edited.note, "second")
            XCTAssertEqual(edited.ribbonColor, .indigo)
            XCTAssertEqual(store.bookmark(for: "b", pageIndex: 7)?.ribbonColor, .matcha)
        }
    }

    func testCoverRibbonFollowsTheLowestBookmarkedPage() async throws {
        let device = try await makeDevice(makeServer([:]), books: [book("a"), book("b")])
        let ribbon = { device.store.readingState(for: "a").bookmarkColor }
        XCTAssertNil(ribbon())

        try mark(device.store, "a", page: 20, .crimson)
        XCTAssertEqual(ribbon(), .crimson)
        try mark(device.store, "a", page: 5, .indigo)
        XCTAssertEqual(ribbon(), .indigo)
        // Newest, but further into the book.
        try mark(device.store, "a", page: 30, .amber)
        XCTAssertEqual(ribbon(), .indigo)
        XCTAssertEqual(device.store.bookmarks(for: "a").map(\.pageIndex), [5, 20, 30])
        XCTAssertNil(device.store.readingState(for: "b").bookmarkColor)

        _ = await relaunch(device)
        XCTAssertEqual(ribbon(), .indigo)
        for (page, next) in [(5, BookmarkRibbonColor.crimson), (20, .amber), (30, nil)] {
            try device.store.removeBookmark(id: XCTUnwrap(device.store.bookmark(for: "a", pageIndex: page)).id)
            XCTAssertEqual(ribbon(), next)
        }
        let restarted = await relaunch(device)
        XCTAssertTrue(restarted.bookmarks.isEmpty)
    }

    // MARK: History

    func testHistoryKeepsTheLatestHundredBooksOncePerBook() async throws {
        let ids = (0 ... ReadingStateStore.historyLimit).map { "b\($0)" }
        let device = try await makeDevice(makeServer([:]), books: ids.map { book($0) })
        for id in ids {
            device.store.updateReadingProgress(bookId: id, currentPage: 1, totalPages: 50)
        }

        XCTAssertEqual(ReadingStateStore.historyLimit, 100)
        XCTAssertEqual(device.store.history.map(\.bookId), ids.dropFirst().reversed())

        // Reading a listed book again moves its entry instead of adding one.
        device.store.updateReadingProgress(bookId: "b50", currentPage: 9, totalPages: 50)
        XCTAssertEqual(device.store.history.count, 100)
        XCTAssertEqual(device.store.history.first?.bookId, "b50")
        XCTAssertEqual(device.store.history.first?.pageIndex, 9)
        XCTAssertEqual(device.store.history.filter { $0.bookId == "b50" }.count, 1)
        device.store.updateReadingProgress(bookId: "b1", currentPage: 2, totalPages: 50, recordHistory: false)
        XCTAssertEqual(device.store.history.first?.bookId, "b50")

        let restarted = await relaunch(device)
        XCTAssertEqual(restarted.history.count, 100)
        XCTAssertEqual(Set(restarted.history.map(\.bookId)).count, 100)
        XCTAssertEqual(restarted.history.first { $0.bookId == "b50" }?.pageIndex, 9)
    }

    // MARK: Deletion

    func testDeletingAShelfOnlyRemovesTheMembership() async throws {
        let device = try await makeDevice(makeServer([:]), books: [book("a"), book("b")])
        device.store.addShelf(name: "Gone")
        device.store.addShelf(name: "Kept")
        let gone = try XCTUnwrap(device.store.shelves.first { $0.name == "Gone" }).id
        let kept = try XCTUnwrap(device.store.shelves.first { $0.name == "Kept" }).id
        for shelf in [gone, kept] {
            device.store.toggleBook("a", inShelf: shelf)
        }
        device.store.toggleBook("b", inShelf: gone)
        await device.store.flushPendingWrites()

        device.store.deleteShelf(id: gone)

        for store in await [device.store, relaunch(device)] {
            XCTAssertFalse(store.shelves.contains { $0.id == gone })
            XCTAssertTrue(store.shelves.contains { $0.id == kept })
            XCTAssertEqual(store.book(id: "a")?.shelfIds, [kept])
            XCTAssertEqual(store.book(id: "b")?.shelfIds, [])
        }
    }

    func testDeletingABookRemovesEverythingAboutIt() async throws {
        let device = try await makeDevice(makeServer([:]), books: [book("kept")])
        let archive = try writeArchive([EPUBFixtures.image("1.png")], named: "Gone.cbz")
        let gone = try await device.store.importLocalEPUB(from: archive)
        let file = try device.store.downloadManager.booksDirectory.appendingPathComponent(XCTUnwrap(gone.localFileName))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        for id in [gone.id, "kept"] {
            try mark(device.store, id, page: 3, .amber)
            device.store.updateReadingProgress(bookId: id, currentPage: 3, totalPages: 50)
        }
        XCTAssertEqual(Set(device.store.continueReadingBooks.map(\.id)), [gone.id, "kept"])
        await device.store.flushPendingWrites()

        device.store.deleteBook(gone)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        for store in await [device.store, relaunch(device)] {
            XCTAssertEqual(store.books.map(\.id), ["kept"])
            XCTAssertEqual(store.bookmarks.map(\.bookId), ["kept"])
            XCTAssertEqual(store.history.map(\.bookId), ["kept"])
            XCTAssertEqual(store.continueReadingBooks.map(\.id), ["kept"])
            XCTAssertNil(store.readingState.existingState(for: gone.id))
        }
    }

    // MARK: Hidden rows

    /// A book missing on the server is hidden, not lost: it returns with its progress, bookmarks and shelves.
    func testHiddenBookSurvivesRestartsAndComesBackIntact() async throws {
        let server = makeServer(["1": .init()])
        var remote = MockDevice.book("1", server: server)
        remote.shelfIds = ["shelf-tsundoku", "shelf-completed"]
        let id = remote.id
        let device = try await makeDevice(server, books: [remote, book("local")])
        let scope = JellyfinLibraryScope(serverId: "srv-1", userId: "user-1", serverURL: server.url)
        func relaunchSignedIn() async -> LibraryStore {
            let store = await relaunch(device)
            device.signIn()
            return store
        }
        device.signIn()
        device.store.updateReadingProgress(bookId: id, currentPage: 40, totalPages: 100)
        try mark(device.store, id, page: 12, .wisteria)
        // A downloaded book would stay.
        device.store.deleteDownloadedFile(for: remote)

        await device.store.applyJellyfinSnapshot([], scope: scope)
        XCTAssertNotNil(device.store.hiddenRemoteBook(id: id)?.remoteMissingSince)

        var store = await relaunchSignedIn()
        XCTAssertEqual(store.books.map(\.id), ["local"])
        XCTAssertTrue(store.continueReadingBooks.isEmpty)
        XCTAssertEqual(store.hiddenRemoteBook(id: id)?.currentPage, 40)
        // Deleting a shelf reaches hidden rows too.
        store.deleteShelf(id: "shelf-completed")

        store = await relaunchSignedIn()
        XCTAssertEqual(store.hiddenRemoteBook(id: id)?.shelfIds, ["shelf-tsundoku"])
        let item = JellyfinBaseItem(id: "1", name: "Book 1", type: "Book", seriesName: "Series 1")
        await store.applyJellyfinSnapshot([item], scope: scope)

        for store in await [store, relaunchSignedIn()] {
            XCTAssertNil(store.hiddenRemoteBook(id: id))
            let restored = try XCTUnwrap(store.book(id: id))
            XCTAssertNil(restored.remoteMissingSince)
            XCTAssertEqual(restored.currentPage, 40)
            XCTAssertEqual(restored.shelfIds, ["shelf-tsundoku"])
            XCTAssertEqual(store.bookmark(for: id, pageIndex: 12)?.ribbonColor, .wisteria)
            XCTAssertEqual(store.history.map(\.bookId), [id])
            XCTAssertEqual(store.continueReadingBooks.map(\.id), [id])
        }
    }
}
