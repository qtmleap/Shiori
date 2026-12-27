@testable import ShioriCore
import XCTest

@MainActor
final class BookFormatTests: LibrarySandboxTestCase {
    func testSupportedFormats() {
        func book(_ ext: String, file: String? = nil) -> MangaItem {
            MangaItem(title: "Book", localFileName: file, fileExtension: ext)
        }
        for ext in ["epub", "EPUB", ".cbz", "Zip", " epub ", "", "kepub", "5", "pdf", "PDF", ".pdf"] {
            XCTAssertTrue(book(ext).isSupportedFormat, ext)
        }
        for ext in ["CBR", ".cbr", "cbr", "cb7", "cbt", "mobi", "azw", "azw3", "fb2", "djvu", "txt"] {
            XCTAssertFalse(book(ext).isSupportedFormat, ext)
        }
        XCTAssertEqual(book(".CBZ").normalizedFileExtension, "cbz")
        XCTAssertNil(book("").normalizedFileExtension)
        XCTAssertNil(book(".", file: "no extension").normalizedFileExtension)
        XCTAssertEqual(book("", file: "Scan.PDF").normalizedFileExtension, "pdf")
        XCTAssertTrue(book("", file: "Scan.PDF").isSupportedFormat)
        XCTAssertFalse(book("", file: "Scan.CBR").isSupportedFormat)
        XCTAssertFalse(book("cbr", file: "jf-1.epub").isSupportedFormat, "downloads are always named .epub")
    }

    func testSyncKeepsUnsupportedBooks() async throws {
        let store = try await makeSandbox().launchAndLoad()
        signIn(store, "alice")
        let remote = ["epub", "pdf", "cbr"].map { ext in
            JellyfinBaseItem(id: ext, name: "Book \(ext)", type: "Book", path: "/library/Book.\(ext.uppercased())")
        }
        for _ in 0 ..< 2 {
            let outcome = await store.applyJellyfinSnapshot(remote, scope: Self.scope("alice"))
            guard case .completed = outcome else { return XCTFail("\(outcome)") }
            let supported = Dictionary(uniqueKeysWithValues: store.books.map { ($0.jellyfinItemId ?? "", $0.isSupportedFormat) })
            XCTAssertEqual(supported, ["epub": true, "pdf": true, "cbr": false])
        }
    }

    // MARK: Reading direction

    func testImageArchiveLeavesTheReadingDirectionToTheUser() async throws {
        let store = try await makeSandbox().launchAndLoad()
        let comic = try writeArchive([EPUBFixtures.image("1.png")], named: "Comic.cbz")
        // The second time from the structure cache.
        for _ in 0 ..< 2 {
            XCTAssertNil(try EPUBParser.open(url: comic).metadata.pageProgressionDirection)
        }
        let summary = await store.importLocalBooks(from: [comic])
        XCTAssertEqual(summary.imported.count, 1)
        XCTAssertNil(summary.imported.first?.preferredDirection)
    }

    /// Records of earlier versions claimed that every image archive is read right to left.
    func testStructureCacheOfAnEarlierVersionIsNotUsed() throws {
        let comic = try writeArchive([EPUBFixtures.image("1.png")], named: "Comic.cbz")
        _ = try EPUBParser.open(url: comic)
        let fingerprint = try XCTUnwrap(EPUBFileFingerprint(url: comic))
        var record = try XCTUnwrap(EPUBMetaStore.load(fingerprint: fingerprint))
        record.direction = ReadingDirection.rtl.rawValue
        record.version = 5
        EPUBMetaStore.save(record, fingerprint: fingerprint)
        XCTAssertNil(try EPUBParser.open(url: comic).metadata.pageProgressionDirection)
    }

    // MARK: Retained library

    func testRetainedOfflineLibraryNeedsADeliberateSignOutAndAVisibleBook() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [
            Self.row("1", user: "alice", file: "jf-1.epub"), MangaItem(id: "local", title: "Local"),
        ]))
        try sandbox.writeBookFile("jf-1.epub")
        let store = await sandbox.launchAndLoad()
        signIn(store, "alice")
        XCTAssertFalse(store.hasRetainedOfflineLibrary, "signed in")

        store.signOutKeepingDownloads()
        XCTAssertTrue(store.hasRetainedOfflineLibrary)
        let relaunched = await sandbox.launchAndLoad()
        XCTAssertTrue(relaunched.hasRetainedOfflineLibrary)

        try await relaunched.signOutAndClearRemoteAccountData()
        XCTAssertFalse(relaunched.hasRetainedOfflineLibrary)
        XCTAssertEqual(relaunched.books.map(\.id), ["local"])

        signIn(relaunched, "bob")
        relaunched.signOutKeepingDownloads()
        XCTAssertFalse(relaunched.hasRetainedOfflineLibrary, "Bob has no books")
    }
}
