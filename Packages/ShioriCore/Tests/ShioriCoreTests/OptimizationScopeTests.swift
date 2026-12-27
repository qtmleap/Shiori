import os
@testable import ShioriCore
import XCTest

/// Which files a batch optimization may touch, and what it reports.
@MainActor
final class OptimizationScopeTests: XCTestCase {
    private var harness: DownloadHarness!
    private var store: LibraryStore!

    override func setUp() async throws {
        harness = try DownloadHarness()
        store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func fileURL(_ id: String) -> URL {
        harness.booksDirectory.appendingPathComponent("\(id).epub")
    }

    private func addBook(_ id: String, source: BookSource, body: Data) throws -> MangaItem {
        try body.write(to: fileURL(id))
        harness.manager.registerLocalFile(named: "\(id).epub", bookId: id, sizeBytes: Int64(body.count))
        return MangaItem(
            id: id, title: id, source: source, jellyfinItemId: source == .jellyfin ? id : nil,
            localFileName: "\(id).epub", fileSizeBytes: Int64(body.count),
        )
    }

    /// Answers by book ID, which is the name of the input file.
    private func compress(to outputs: [String: Data]) -> OSAllocatedUnfairLock<[String]> {
        let inputs = OSAllocatedUnfairLock(initialState: [String]())
        store.compressDownloadedBook = { input, output, _, _, _ in
            let id = input.deletingPathExtension().lastPathComponent
            inputs.withLock { $0.append(id) }
            guard let body = outputs[id] else { throw EPUBParserError.unreadableArchive }
            try body.write(to: output)
            return .init(
                originalBytes: DownloadValidator.byteCount(of: input),
                compressedBytes: Int64(body.count),
                processedImageCount: 1,
                reencodedImageCount: 1,
            )
        }
        return inputs
    }

    func testImportedBooksAndSamplesAreNeverCompressed() async throws {
        let (large, small) = try (DownloadFixtures.cbz(.red, pages: 4), DownloadFixtures.cbz(.red, pages: 2))
        store.books = try [
            addBook("remote", source: .jellyfin, body: large),
            addBook("imported", source: .local, body: large),
            addBook("sample", source: .sample, body: large),
        ]
        let inputs = compress(to: ["remote": small, "imported": small, "sample": small])
        XCTAssertEqual(store.optimizableBooks(for: .high).map(\.id), ["remote"])
        XCTAssertEqual(store.optimizableBookCount(for: .high), 1)
        XCTAssertEqual(store.optimizableBookCount(for: .original), 0)
        XCTAssertEqual(store.unoptimizedDownloadedBookCount, 1)

        let summary = await store.optimizeDownloadedBooks(quality: .high)

        XCTAssertEqual(summary, .init(optimizedCount: 1, savedBytes: Int64(large.count - small.count)))
        XCTAssertEqual(inputs.withLock { $0 }, ["remote"])
        XCTAssertEqual(store.optimizationItems.map(\.id), ["remote"])
        XCTAssertEqual(try Data(contentsOf: fileURL("remote")), small)
        for id in ["imported", "sample"] {
            XCTAssertEqual(try Data(contentsOf: fileURL(id)), large, id)
            XCTAssertNil(store.book(id: id)?.optimizedQuality, id)
        }
        XCTAssertEqual(store.unoptimizedDownloadedBookCount, 0)

        let again = await store.optimizeDownloadedBooks(quality: .high)
        XCTAssertEqual(again, .init(skippedCount: 1), "imported books are not part of the batch at all")
    }

    func testEveryOutcomeIsCountedAndAnUnreadableCopyIsNotInstalled() async throws {
        let (large, small) = try (DownloadFixtures.cbz(.red, pages: 4), DownloadFixtures.cbz(.red, pages: 2))
        let broken = try DownloadFixtures.zip([("001.png", Data("not an image".utf8))])
        XCTAssertLessThan(broken.count, large.count)
        let ids = ["smaller", "same", "broken", "failing", "done"]
        store.books = try ids.map { id in
            var book = try addBook(id, source: .jellyfin, body: large)
            if id == "done" {
                book.optimizedQuality = .compact
            }
            return book
        }
        _ = compress(to: ["smaller": small, "same": large, "broken": broken])

        let summary = await store.optimizeDownloadedBooks(quality: .high)

        XCTAssertEqual(summary, .init(
            optimizedCount: 1, skippedCount: 1, unchangedCount: 1, failedCount: 2, savedBytes: Int64(large.count - small.count),
        ))
        XCTAssertEqual(store.optimizationCompletedCount, 4)
        let statuses = Dictionary(uniqueKeysWithValues: store.optimizationItems.map { ($0.id, $0.status) })
        XCTAssertEqual(statuses["broken"], .failed)
        XCTAssertEqual(statuses["failing"], .failed)
        XCTAssertEqual(statuses["same"], .unchanged(bytes: Int64(large.count)))
        XCTAssertEqual(try Data(contentsOf: fileURL("broken")), large, "an unreadable copy replaced the download")
        XCTAssertNil(store.book(id: "broken")?.optimizedQuality)
        XCTAssertEqual(store.book(id: "broken")?.fileSizeBytes, Int64(large.count))
    }

    // MARK: Backups

    func testOptimizedCopyStaysOutOfBackups() async throws {
        let (large, small) = try (DownloadFixtures.cbz(.red, pages: 4), DownloadFixtures.cbz(.red, pages: 2))
        store.books = try [addBook("remote", source: .jellyfin, body: large)]
        XCTAssertEqual(fileURL("remote").isExcludedFromBackup, false, "precondition")
        _ = compress(to: ["remote": small])

        let summary = await store.optimizeDownloadedBooks(quality: .high)

        XCTAssertEqual(summary.optimizedCount, 1)
        XCTAssertEqual(fileURL("remote").isExcludedFromBackup, true)
    }

    func testDownloadsStayOutOfBackupsAlsoWhenReplaced() async throws {
        for color in [UIColor.red, .blue] {
            let url = try await harness.download(body: DownloadFixtures.cbz(color)).get()
            XCTAssertEqual(url.isExcludedFromBackup, true)
        }
    }
}

@MainActor
final class BackupMigrationTests: LibrarySandboxTestCase {
    func testLaunchTakesOnlyJellyfinFilesOutOfTheBackup() async throws {
        let sandbox = try makeSandbox()
        var missing = Self.row("3", user: "alice", file: "jf-3.epub")
        missing.remoteMissingSince = Date()
        try await sandbox.seed(.init(books: [
            Self.row("1", user: "alice", file: "jf-1.epub"),
            Self.row("2", user: "bob", file: "jf-2.epub"),
            missing,
            Self.row("4", user: "alice"),
            MangaItem(id: "imported", title: "Imported", source: .local, localFileName: "imported.cbz"),
        ]))
        let names = ["jf-1.epub", "jf-2.epub", "jf-3.epub", "jf-4.epub", "imported.cbz"]
        for name in names {
            try sandbox.writeBookFile(name)
            XCTAssertEqual(sandbox.booksDirectory.appendingPathComponent(name).isExcludedFromBackup, false)
        }

        let store = await sandbox.launchAndLoad()
        await store.backupExclusionTask?.value

        for name in names {
            let isExcluded = sandbox.booksDirectory.appendingPathComponent(name).isExcludedFromBackup
            XCTAssertEqual(isExcluded, name != "imported.cbz", name)
        }
        XCTAssertEqual(sandbox.booksDirectory.isExcludedFromBackup, false, "would cover imported files too")
    }
}
