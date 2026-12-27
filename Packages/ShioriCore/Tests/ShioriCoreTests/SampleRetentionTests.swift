@testable import ShioriCore
import XCTest

/// Real books replace the bundled samples, but never what the user did with one.
@MainActor
final class SampleRetentionTests: LibrarySandboxTestCase {
    private static let annotated: Set = ["bookmarked", "history", "started", "chapter", "finished", "opened"]

    /// One sample per kind of annotation and one that only has what every fresh sample has.
    private func seed(_ sandbox: LibrarySandbox, with other: [MangaItem] = []) async throws {
        var samples = (Self.annotated.sorted() + ["untouched"]).map { id in
            MangaItem(id: id, title: id, source: .sample, localFileName: "\(id).epub", totalPages: 10)
        }
        func edit(_ id: String, _ change: (inout MangaItem) -> Void) {
            for index in samples.indices where samples[index].id == id {
                change(&samples[index])
            }
        }
        edit("started") { $0.currentPage = 4 }
        edit("chapter") { $0.chapterProgress = 0.5 }
        edit("finished") { $0.isCompleted = true }
        edit("opened") { $0.lastReadDate = Date(timeIntervalSince1970: 1_700_000_000) }
        edit("untouched") { ($0.isFavorite, $0.shelfIds) = (true, ["shelf-tsundoku"]) }
        try await sandbox.seed(.init(
            books: samples + other,
            bookmarks: [ShioriBookmark(bookId: "bookmarked", bookTitle: "", pageIndex: 1, totalPages: 10)],
            history: [ReadingHistoryEntry(bookId: "history", bookTitle: "", pageIndex: 0, totalPages: 10)],
        ))
        for sample in samples {
            try sandbox.writeBookFile("\(sample.id).epub")
        }
    }

    private func assertOnlyTheUntouchedSampleIsGone(
        _ sandbox: LibrarySandbox,
        _ store: LibraryStore,
        line: UInt = #line,
    ) async throws {
        XCTAssertEqual(Set(store.books.filter { $0.source == .sample }.map(\.id)), Self.annotated, line: line)
        XCTAssertEqual(store.bookmarks.map(\.bookId), ["bookmarked"], line: line)
        XCTAssertEqual(store.history.map(\.bookId), ["history"], line: line)
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.filter { $0.source == .sample }.map(\.id)), Self.annotated, line: line)
        XCTAssertEqual(stored.bookmarks.count, 1, line: line)
        XCTAssertEqual(stored.history.count, 1, line: line)
        let files = try Set(sandbox.bookFiles())
        XCTAssertTrue(files.isSuperset(of: Self.annotated.map { "\($0).epub" }), line: line)
        XCTAssertFalse(files.contains("untouched.epub"), line: line)
    }

    func testImportKeepsAnnotatedSamples() async throws {
        let sandbox = try makeSandbox()
        try await seed(sandbox)
        let store = await sandbox.launchAndLoad()
        XCTAssertEqual(store.books.count, Self.annotated.count + 1, "nothing replaces them yet")
        _ = try await store.importLocalEPUB(from: writeArchive([EPUBFixtures.image("1.png")], named: "Real.cbz"))
        try await assertOnlyTheUntouchedSampleIsGone(sandbox, store)
    }

    func testLaunchKeepsAnnotatedSamples() async throws {
        let sandbox = try makeSandbox()
        try await seed(sandbox, with: [MangaItem(id: "real", title: "Real")])
        try await assertOnlyTheUntouchedSampleIsGone(sandbox, sandbox.launchAndLoad())
    }

    func testSyncKeepsAnnotatedSamples() async throws {
        let sandbox = try makeSandbox()
        try await seed(sandbox)
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        await sync(store, ["1"], as: Self.scope("alice"))
        try await assertOnlyTheUntouchedSampleIsGone(sandbox, store)
    }
}
