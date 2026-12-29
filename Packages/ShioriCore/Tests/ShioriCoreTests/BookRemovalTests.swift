@testable import ShioriCore
import XCTest

/// P0-1: evicting a download and removing a book are different things, and neither can hit the wrong kind of book.
@MainActor
final class BookRemovalTests: LibrarySandboxTestCase {
    private func makeLibrary() async throws -> (LibrarySandbox, LibraryStore) {
        let sandbox = try makeSandbox()
        var remote = Self.row("1", user: "alice", file: "jf-1.epub")
        (remote.optimizedQuality, remote.shelfIds) = (.high, ["shelf-tsundoku"])
        try await sandbox.seed(.init(books: [
            remote,
            MangaItem(id: "local", title: "Local", localFileName: "local.epub"),
            MangaItem(id: "other", title: "Other", localFileName: "other.epub"),
        ]))
        for name in ["jf-1.epub", "local.epub", "other.epub"] {
            try sandbox.writeBookFile(name)
        }
        let store = await sandbox.launchAndLoad()
        return (sandbox, store)
    }

    private func annotate(_ store: LibraryStore, _ id: String) throws {
        let book = try XCTUnwrap(store.book(id: id))
        store.upsertBookmark(
            book: book, pageIndex: 5, totalPages: 100, chapterTitle: nil, note: "keep", ribbonColor: .matcha,
        )
        store.updateReadingProgress(bookId: id, currentPage: 30, totalPages: 100)
        store.toggleFavorite(bookId: id)
    }

    func testEvictingADownloadKeepsEverythingElse() async throws {
        let (sandbox, store) = try await makeLibrary()
        try annotate(store, "jf-1")
        let edits = Set(store.pendingRemoteMutations.values)
        XCTAssertEqual(edits.count, 2)

        try store.deleteDownloadedFile(for: XCTUnwrap(store.book(id: "jf-1")))
        await store.flushPendingWrites()

        try await waitUntil { try !sandbox.bookFiles().contains("jf-1.epub") }
        let stored = try await sandbox.persisted()
        XCTAssertNil(store.activeBook(id: "jf-1"), "signed out, it could not be opened any more")
        signIn(store, "alice")
        for book in try [XCTUnwrap(store.activeBook(id: "jf-1")), XCTUnwrap(stored.books.first { $0.id == "jf-1" })] {
            XCTAssertNil(book.localFileName)
            XCTAssertNil(book.optimizedQuality)
            XCTAssertEqual(book.currentPage, 30)
            XCTAssertTrue(book.isFavorite)
            XCTAssertEqual(book.shelfIds, ["shelf-tsundoku"])
        }
        XCTAssertEqual(stored.bookmarks.map(\.note), ["keep"])
        XCTAssertEqual(stored.history.map(\.bookId), ["jf-1"])
        XCTAssertEqual(Set(stored.pendingMutations), edits)
        XCTAssertFalse(store.downloadManager.isDownloaded(Self.row("1", user: "alice")))
    }

    func testLocalBooksCannotLoseOnlyTheirFile() async throws {
        let (sandbox, store) = try await makeLibrary()
        var spoofed = try XCTUnwrap(store.book(id: "local"))
        store.deleteDownloadedFile(for: spoofed)
        // What the caller claims about the book does not matter.
        spoofed.source = .jellyfin
        store.deleteDownloadedFile(for: spoofed)
        XCTAssertNotNil(store.book(id: "local")?.localFileName)
        store.deleteDownloadedFile(for: MangaItem(id: "jf-404", title: "Gone", source: .jellyfin, localFileName: "local.epub"))
        XCTAssertEqual(try sandbox.bookFiles(), ["jf-1.epub", "local.epub", "other.epub"])
    }

    func testSamplesAreRemovedLikeLocalBooks() async throws {
        let sandbox = try makeSandbox()
        let sample = MangaItem(id: "sample", title: "Sample", source: .sample, localFileName: "sample.epub")
        try await sandbox.seed(.init(books: [sample]))
        try sandbox.writeBookFile("sample.epub")
        let store = await sandbox.launchAndLoad()
        store.deleteDownloadedFile(for: sample)
        XCTAssertEqual(try sandbox.bookFiles(), ["sample.epub"])
        XCTAssertTrue(LibraryStore.canRemoveFromLibrary(sample))
        XCTAssertTrue(store.removeLocalBook(sample))
        XCTAssertTrue(store.books.isEmpty)
        try await waitUntil { try sandbox.bookFiles().isEmpty }
    }

    func testRemovingALocalBookRejectsJellyfinBooksWhateverTheCallerClaims() async throws {
        let (sandbox, store) = try await makeLibrary()
        try annotate(store, "jf-1")
        let edits = Set(store.pendingRemoteMutations.values)
        let remote = try XCTUnwrap(store.book(id: "jf-1"))
        var spoofed = remote
        spoofed.source = .local

        XCTAssertFalse(LibraryStore.canRemoveFromLibrary(remote))
        XCTAssertFalse(store.removeLocalBook(remote))
        XCTAssertFalse(store.removeLocalBook(spoofed))
        XCTAssertFalse(store.removeLocalBook(MangaItem(id: "404", title: "Absent")))

        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.count, 3)
        XCTAssertEqual(Set(stored.pendingMutations), edits)
        XCTAssertEqual(stored.bookmarks.count, 1)
        XCTAssertEqual(try sandbox.bookFiles().count, 3)
    }

    func testRemovingALocalBookDeletesItsFileAndAnnotations() async throws {
        let (sandbox, store) = try await makeLibrary()
        for id in ["local", "jf-1"] {
            try annotate(store, id)
        }
        var spoofed = try XCTUnwrap(store.book(id: "local"))
        spoofed.source = .jellyfin
        spoofed.localFileName = "jf-1.epub"

        XCTAssertTrue(store.removeLocalBook(spoofed), "decided by the stored book")

        XCTAssertNil(store.activeBook(id: "local"))
        await store.flushPendingWrites()
        try await waitUntil { try sandbox.bookFiles() == ["jf-1.epub", "other.epub"] }
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), ["jf-1", "other"])
        XCTAssertEqual(stored.bookmarks.map(\.bookId), ["jf-1"])
        XCTAssertEqual(stored.history.map(\.bookId), ["jf-1"])
    }

    func testTheOldDeleteCallNeverRemovesAJellyfinBook() async throws {
        let (sandbox, store) = try await makeLibrary()
        try annotate(store, "jf-1")
        try store.deleteBook(XCTUnwrap(store.book(id: "jf-1")))
        try store.deleteBook(XCTUnwrap(store.book(id: "local")))
        signIn(store, "alice")
        XCTAssertNil(try XCTUnwrap(store.book(id: "jf-1")).localFileName)
        XCTAssertEqual(store.bookmarks(for: "jf-1").count, 1)
        XCTAssertNil(store.book(id: "local"))
        try await waitUntil { try sandbox.bookFiles() == ["other.epub"] }
    }

    func testEvictingAHiddenBookKeepsItHidden() async throws {
        let (sandbox, store) = try await makeLibrary()
        var missing = Self.row("2", user: "alice", file: "jf-2.epub")
        missing.remoteMissingSince = Date()
        store.hiddenRemoteBooks[missing.id] = missing
        try sandbox.writeBookFile("jf-2.epub")
        store.downloadManager.registerLocalFile(named: "jf-2.epub", bookId: missing.id, sizeBytes: 4)
        store.deleteDownloadedFile(for: missing)
        XCTAssertNil(try XCTUnwrap(store.hiddenRemoteBook(id: missing.id)).localFileName)
        XCTAssertNotNil(store.hiddenRemoteBook(id: missing.id)?.remoteMissingSince)
    }

    func testWipingBooksCleansEveryIndex() async throws {
        let (sandbox, store) = try await makeLibrary()
        let rows = ["hidden", "inactive", "ambiguous"].map { Self.row($0, user: "alice", file: "jf-\($0).epub") }
        store.hiddenRemoteBooks[rows[0].id] = rows[0]
        store.inactiveAccountRemoteBooks[rows[1].id] = rows[1]
        store.ambiguousLegacyRemoteBooks[rows[2].id] = rows[2]
        store.writer?.upsertBooks(rows)
        for row in rows {
            try sandbox.writeBookFile("\(row.id).epub")
            store.downloadManager.registerLocalFile(named: "\(row.id).epub", bookId: row.id, sizeBytes: 4)
        }
        store.removeBooks(rows + store.books)
        XCTAssertTrue(store.allKnownBooks.isEmpty)
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertTrue(stored.books.isEmpty)
        try await waitUntil { try sandbox.bookFiles().isEmpty }
    }

    // MARK: Verified deletion

    private func setPermissions(_ permissions: Int, of directory: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: directory.path)
    }

    private func failedBookIds(of store: LibraryStore, during action: () throws -> Void) rethrows -> [String] {
        var ids: [String] = []
        store.onDownloadEvent = { event in
            if case let .failed(bookId, _) = event {
                ids.append(bookId)
            }
        }
        try action()
        store.onDownloadEvent = nil
        return ids
    }

    func testDeleteDownloadedFileRemovesUnindexedDiskFile() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [Self.row("1", user: "alice", file: "jf-1.epub")]))
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        // Written behind the back of the file index, after its first scan.
        await store.downloadManager.refreshTask?.value
        try sandbox.writeBookFile("jf-1.epub")

        XCTAssertTrue(try store.deleteDownloadedFile(for: XCTUnwrap(store.book(id: "jf-1"))))

        XCTAssertEqual(try sandbox.bookFiles(), [])
        XCTAssertNil(try XCTUnwrap(store.book(id: "jf-1")).localFileName)
    }

    func testFailedDeleteDownloadedFileSurfacesErrorPreservesDBStateAndAllowsRetry() async throws {
        let (sandbox, store) = try await makeLibrary()
        signIn(store, "alice")
        let remote = try XCTUnwrap(store.book(id: "jf-1"))
        defer { try? setPermissions(0o700, of: sandbox.booksDirectory) }
        try setPermissions(0o500, of: sandbox.booksDirectory)

        var deleted = true
        let failed = failedBookIds(of: store) { deleted = store.deleteDownloadedFile(for: remote) }

        XCTAssertFalse(deleted)
        XCTAssertEqual(failed, ["jf-1"])
        let progress = store.downloadManager.progress(for: remote)
        XCTAssertNotNil(progress.lastErrorMessage)
        XCTAssertEqual(progress.state, .downloaded)
        XCTAssertEqual(store.book(id: "jf-1")?.localFileName, "jf-1.epub")
        XCTAssertTrue(try sandbox.bookFiles().contains("jf-1.epub"))
        await store.flushPendingWrites()
        let kept = try await sandbox.persisted()
        XCTAssertEqual(kept.books.first { $0.id == "jf-1" }?.localFileName, "jf-1.epub")

        try setPermissions(0o700, of: sandbox.booksDirectory)
        XCTAssertTrue(store.deleteDownloadedFile(for: remote))
        XCTAssertFalse(try sandbox.bookFiles().contains("jf-1.epub"))
        XCTAssertNil(store.book(id: "jf-1")?.localFileName)
        XCTAssertNil(progress.lastErrorMessage)
        XCTAssertEqual(progress.state, .notDownloaded)
    }

    func testFailedRemoveLocalBookKeepsRowAnnotationsAndFileUntilRetrySucceeds() async throws {
        let (sandbox, store) = try await makeLibrary()
        try annotate(store, "local")
        let local = try XCTUnwrap(store.book(id: "local"))
        defer { try? setPermissions(0o700, of: sandbox.booksDirectory) }
        try setPermissions(0o500, of: sandbox.booksDirectory)

        var removed = true
        let failed = failedBookIds(of: store) { removed = store.removeLocalBook(local) }

        XCTAssertFalse(removed)
        XCTAssertEqual(failed, ["local"])
        XCTAssertNotNil(store.downloadManager.progress(for: local).lastErrorMessage)
        XCTAssertNotNil(store.book(id: "local"))
        XCTAssertTrue(try sandbox.bookFiles().contains("local.epub"))
        await store.flushPendingWrites()
        let kept = try await sandbox.persisted()
        XCTAssertTrue(kept.books.contains { $0.id == "local" })
        XCTAssertEqual(kept.bookmarks.map(\.bookId), ["local"])
        XCTAssertEqual(kept.history.map(\.bookId), ["local"])

        try setPermissions(0o700, of: sandbox.booksDirectory)
        XCTAssertTrue(store.removeLocalBook(local))
        XCTAssertNil(store.book(id: "local"))
        XCTAssertFalse(try sandbox.bookFiles().contains("local.epub"))
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertFalse(stored.books.contains { $0.id == "local" })
        XCTAssertTrue(stored.bookmarks.isEmpty)
        XCTAssertTrue(stored.history.isEmpty)
    }

    /// `fileExists` is also false for a directory that cannot be reached, so that must not count as nothing to delete.
    func testUnreachableBooksDirectoryIsNotMistakenForAnAbsentOne() async throws {
        let sandbox = try makeSandbox()
        // The books directory needs a parent of its own: the sandbox directory also holds the database.
        let parent = sandbox.directory.appendingPathComponent("vault", isDirectory: true)
        let books = parent.appendingPathComponent("books", isDirectory: true)
        let file = books.appendingPathComponent("local.epub")
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        try Data("file".utf8).write(to: file)
        try await sandbox.seed(.init(books: [MangaItem(id: "local", title: "Local", localFileName: "local.epub")]))
        let session = MockJellyfinServer.sessionConfiguration()
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(
                sessionConfiguration: session, defaults: sandbox.defaults, credentialStore: sandbox.credentials,
            ),
            downloadManager: DownloadManager(
                booksDirectory: books, sessionConfiguration: session, ledgerURL: sandbox.ledgerURL,
            ),
            defaults: sandbox.defaults,
            legacyStateURL: sandbox.legacyURL,
            storeSpec: .customURL(sandbox.storeURL),
        )
        await store.waitUntilLoaded()
        await store.downloadManager.refreshTask?.value
        try annotate(store, "local")
        let local = try XCTUnwrap(store.book(id: "local"))
        defer { try? setPermissions(0o700, of: parent) }
        try setPermissions(0o000, of: parent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: books.path), "looks absent")

        var removed = true
        let failed = failedBookIds(of: store) { removed = store.removeLocalBook(local) }

        XCTAssertFalse(removed)
        XCTAssertEqual(failed, ["local"])
        XCTAssertNotNil(store.downloadManager.progress(for: local).lastErrorMessage)
        XCTAssertNotNil(store.book(id: "local"))
        await store.flushPendingWrites()
        let kept = try await sandbox.persisted()
        XCTAssertEqual(kept.books.map(\.id), ["local"])
        XCTAssertEqual(kept.bookmarks.map(\.bookId), ["local"])
        XCTAssertEqual(kept.history.map(\.bookId), ["local"])

        try setPermissions(0o700, of: parent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(store.removeLocalBook(local))
        XCTAssertNil(store.book(id: "local"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertTrue(stored.books.isEmpty)
        XCTAssertTrue(stored.bookmarks.isEmpty)
        XCTAssertTrue(stored.history.isEmpty)
    }
}

/// P1-1
@MainActor
final class BatchImportTests: LibrarySandboxTestCase {
    func testBatchKeepsGoodFilesAndReportsTheFirstError() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        store.seedSampleEPUBs()
        XCTAssertTrue(store.books.allSatisfy { $0.source == .sample })
        let samples = Set(store.books.compactMap(\.localFileName))
        XCTAssertFalse(samples.isEmpty)
        let image = EPUBFixtures.image("1.png")
        let corrupt = try writeArchive([image], named: "Corrupt.epub")
        try Data("not a zip".utf8).write(to: corrupt)
        let urls = try [
            corrupt,
            writeArchive([
                EPUBFixtures.container(),
                EPUBFixtures.opf(
                    metadata: "<dc:title>Novel</dc:title>",
                    manifest: EPUBFixtures.item("p1", "p1.xhtml"),
                    spine: "<itemref idref=\"p1\"/>",
                ),
                EPUBFixtures.page("OEBPS/p1.xhtml", "<p>Text</p>"),
            ], named: "novel.epub"),
            writeArchive([EPUBFixtures.text("readme.txt", "no pages")], named: "Empty.zip"),
            writeArchive([image], named: "Comic 2.cbz"),
            writeArchive([image], named: "Scans.zip"),
        ]

        let summary = await store.importLocalBooks(from: urls)

        XCTAssertEqual(summary.imported.map(\.title), ["Novel", "Comic 2", "Scans"])
        XCTAssertEqual(summary.imported.map(\.fileExtension), ["epub", "cbz", "zip"])
        XCTAssertEqual(summary.firstErrorMessage, EPUBParserError.unreadableArchive.localizedDescription)
        XCTAssertEqual(Set(store.books.map(\.id)), Set(summary.imported.map(\.id)), "samples make way for real books")
        let expected = summary.imported.compactMap(\.localFileName).sorted()
        try await waitUntil { try sandbox.bookFiles() == expected }

        let clean = await store.importLocalBooks(from: [urls[3]])
        XCTAssertNil(clean.firstErrorMessage)
        XCTAssertEqual(clean.imported.count, 1)
    }
}
