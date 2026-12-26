@testable import ShioriCore
import XCTest

@MainActor
final class DownloadValidationTests: XCTestCase {
    private var harness: DownloadHarness!

    override func setUp() async throws {
        harness = try DownloadHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
    }

    func testDownloadRejectsHTTP404And500WithoutCreatingFile() async throws {
        let body = try DownloadFixtures.cbz(.red)
        for status in [404, 500] {
            let result = await harness.download(status: status, body: body)

            XCTAssertEqual(result.validationError, .httpStatus(status))
            XCTAssertEqual(try harness.directoryContents(), [])
            XCTAssertEqual(harness.progress.state, .failed(DownloadValidationError.httpStatus(status).localizedDescription))
            XCTAssertNotNil(harness.progress.lastErrorMessage)
            XCTAssertEqual(harness.manager.activeDownloadCount, 0)
        }

        let url = try XCTUnwrap(URL(string: "http://jellyfin.test/Items/1/Download"))
        let nonHTTP = URLResponse(url: url, mimeType: nil, expectedContentLength: 1, textEncodingName: nil)
        XCTAssertThrowsError(try DownloadValidator.validateHTTPResponse(nonHTTP, requestURL: url))
    }

    func testDownloadRejects200HTMLCorruptZIPAndUndecodableImages() async throws {
        let cbz = try DownloadFixtures.cbz(.red)
        let bodies = try [
            Data("<html><body>Sign in</body></html>".utf8),
            cbz.prefix(cbz.count / 2),
            DownloadFixtures.zip([("001.jpg", Data("not a jpeg".utf8)), ("002.png", Data("nor a png".utf8))]),
        ]
        for body in bodies {
            let result = await harness.download(body: body)

            guard case .invalidArchive = result.validationError else {
                return XCTFail("expected invalidArchive, got \(result)")
            }
            XCTAssertEqual(try harness.directoryContents(), [])
            XCTAssertFalse(harness.progress.state.isDownloaded)
            XCTAssertNotNil(harness.progress.lastErrorMessage)
        }

        let empty = try harness.writeTemporaryFile(Data())
        XCTAssertThrowsError(try DownloadValidator.validateBookFile(at: empty)) {
            XCTAssertEqual($0 as? DownloadValidationError, .emptyFile)
        }
    }

    func testDownloadRejectsValidZIPWithZeroReadablePagesAsEmptyBook() async throws {
        let body = try DownloadFixtures.zip([("readme.txt", Data("no pages".utf8))])
        let result = await harness.download(body: body)

        XCTAssertEqual(result.validationError, .emptyBook)
        XCTAssertEqual(try harness.directoryContents(), [])

        // Validation must not populate the persistent structure cache for temporary files.
        let file = try harness.writeTemporaryFile(DownloadFixtures.cbz(.red))
        _ = try DownloadValidator.validateBookFile(at: file)
        let fingerprint = try XCTUnwrap(EPUBFileFingerprint(url: file))
        XCTAssertNil(EPUBMetaStore.load(fingerprint: fingerprint))
        _ = try EPUBParser.open(url: file)
        XCTAssertNotNil(EPUBMetaStore.load(fingerprint: fingerprint))
    }

    func testFailedRedownloadPreservesExistingFileRestoresDownloadedStateAndExposesError() async throws {
        let original = try DownloadFixtures.cbz(.red)
        let destination = try await harness.download(body: original).get()
        let bytes = harness.manager.downloadedBytes

        for (status, body) in [(500, Data("boom".utf8)), (200, Data("<html></html>".utf8))] {
            let result = await harness.download(status: status, body: body)

            XCTAssertNotNil(result.validationError)
            XCTAssertEqual(harness.progress.state, .downloaded)
            XCTAssertNotNil(harness.progress.lastErrorMessage)
            XCTAssertEqual(try Data(contentsOf: destination), original)
            XCTAssertEqual(harness.manager.downloadedBytes, bytes)
        }

        let replacement = try DownloadFixtures.cbz(.blue, pages: 3)
        _ = try await harness.download(body: replacement).get()

        XCTAssertNil(harness.progress.lastErrorMessage)
        XCTAssertEqual(try Data(contentsOf: destination), replacement)
        XCTAssertEqual(try harness.directoryContents(), [destination.lastPathComponent])
        XCTAssertEqual(harness.manager.downloadedBytes, Int64(replacement.count))
        XCTAssertEqual(try EPUBParser.openCached(url: destination).pageCount, 3)
    }

    func testCancelDuringValidationAndImmediateRestartUsesAttemptTokenIsolation() async throws {
        let gate = ValidationGate()
        harness.manager.validateBook = { try gate.validate($0) }
        var staleResults = 0

        try harness.start(body: DownloadFixtures.cbz(.red)) { _ in staleResults += 1 }
        try await waitUntil { gate.firstURL != nil }
        harness.manager.cancelDownload(bookId: harness.bookId)
        XCTAssertEqual(harness.progress.state, .notDownloaded)

        let newer = try DownloadFixtures.cbz(.blue, pages: 3)
        let destination = try await harness.download(body: newer).get()

        gate.release.signal()
        let staleFile = try XCTUnwrap(gate.firstURL)
        try await waitUntil { !FileManager.default.fileExists(atPath: staleFile.path) }

        XCTAssertEqual(gate.firstSawCancellation, true)
        XCTAssertEqual(staleResults, 0)
        XCTAssertEqual(try Data(contentsOf: destination), newer)
        XCTAssertEqual(harness.progress.state, .downloaded)
        XCTAssertNil(harness.progress.lastErrorMessage)
        XCTAssertEqual(harness.manager.activeDownloadCount, 0)

        // Cancelling a re-download keeps the existing copy readable and stays silent.
        try harness.start(body: DownloadFixtures.cbz(.green)) { _ in staleResults += 1 }
        harness.manager.cancelDownload(bookId: harness.bookId)
        XCTAssertEqual(harness.progress.state, .downloaded)
        XCTAssertNil(harness.progress.lastErrorMessage)
        XCTAssertEqual(staleResults, 0)
        XCTAssertEqual(try Data(contentsOf: destination), newer)
    }

    func testValidCBZAndEPUBSucceedIncludingBlankCoverFallbackToReadablePage() async throws {
        let brokenCover = try DownloadFixtures.zip([
            ("001.jpg", Data("broken cover".utf8)),
            ("002.png", DownloadFixtures.png(.red)),
        ])
        _ = try await harness.download(body: brokenCover).get()

        let sample = harness.temporaryDirectory.appendingPathComponent("sample.epub")
        try SampleEPUBGenerator.generateEPUB(spec: SampleEPUBGenerator.defaultSamples[0], at: sample)
        let metadata = try DownloadValidator.validateBookFile(at: sample)
        XCTAssertEqual(metadata.pageCount, SampleEPUBGenerator.defaultSamples[0].pageCount)
        XCTAssertEqual(metadata.direction, .rtl)
        XCTAssertTrue(metadata.isImageBook)

        for quality in [DownloadQuality.original, .ultraCompact] {
            let destination = try await harness.download(body: Data(contentsOf: sample), quality: quality).get()
            XCTAssertEqual(try DownloadValidator.validateBookFile(at: destination).pageCount, metadata.pageCount)
            XCTAssertEqual(harness.progress.state, .downloaded)
            XCTAssertEqual(harness.manager.activeDownloadCount, 0)
        }
    }

    func testDeleteDuringActiveAttemptIsFinalAndNeverHitsTheReplacementFile() async throws {
        let original = try DownloadFixtures.cbz(.red)
        let destination = try await harness.download(body: original).get()
        let gate = ValidationGate()
        harness.manager.validateBook = { try gate.validate($0) }
        var staleResults = 0
        try harness.start(body: DownloadFixtures.cbz(.green)) { _ in staleResults += 1 }
        try await waitUntil { gate.firstURL != nil }

        harness.manager.deleteDownloadedFile(for: harness.item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "the path is free right away")
        XCTAssertEqual(harness.progress.state, .notDownloaded)
        XCTAssertEqual(harness.manager.activeDownloadCount, 0)
        XCTAssertEqual(harness.manager.downloadedBytes, 0)

        gate.release.signal()
        let staleFile = try XCTUnwrap(gate.firstURL)
        try await waitUntil { !FileManager.default.fileExists(atPath: staleFile.path) }
        try await waitUntil { (try? harness.directoryContents()) == [] }
        XCTAssertEqual(harness.progress.state, .notDownloaded)
        XCTAssertEqual(staleResults, 0)

        // Re-downloading right after a deletion must not lose the new file to the old one's removal.
        let newer = try DownloadFixtures.cbz(.blue, pages: 3)
        for _ in 0 ..< 5 {
            _ = try await harness.download(body: newer).get()
            harness.manager.deleteDownloadedFile(for: harness.item)
        }
        _ = try await harness.download(body: newer).get()
        try await waitUntil { (try? harness.directoryContents()) == [destination.lastPathComponent] }
        XCTAssertEqual(try Data(contentsOf: destination), newer)
        XCTAssertEqual(harness.manager.downloadedBytes, Int64(newer.count))
    }

    func testFinalizationOfDeletedOrReplacedDownloadIsDiscarded() async throws {
        for redownloads in [false, true] {
            let gate = ExtractionGate()
            let store = makeStore()
            store.readDownloadedBookInfo = { gate.read($0) }
            try harness.stub(body: DownloadFixtures.cbz(.red))
            store.downloadBook(harness.item)
            try await waitUntil { gate.started == 1 }

            store.deleteDownloadedFile(for: harness.item)
            if redownloads {
                try harness.stub(body: DownloadFixtures.cbz(.blue, pages: 3))
                store.downloadBook(harness.item)
                try await waitUntil { store.book(id: harness.bookId)?.totalPages == 3 }
            }
            gate.release.signal()
            try await waitUntil { gate.finished == gate.started && harness.manager.pendingBackgroundFinalizations == 0 }

            let book = try XCTUnwrap(store.book(id: harness.bookId))
            XCTAssertEqual(book.totalPages, redownloads ? 3 : 0)
            XCTAssertEqual(book.localFileName, redownloads ? "\(harness.bookId).epub" : nil)
            XCTAssertEqual(harness.progress.state, redownloads ? .downloaded : .notDownloaded)
            XCTAssertNil(harness.progress.lastErrorMessage)
            harness.manager.deleteDownloadedFile(for: harness.item)
        }
    }

    func testIllustratedNovelKeepsChapterProgressOnDownloadAndOpen() async throws {
        var item = harness.item
        (item.currentPage, item.totalPages, item.chapterProgress, item.lastReadDate) = (1, 3, 0.4, Date())
        let store = makeStore(item)
        try harness.stub(body: DownloadFixtures.illustratedNovel())
        store.downloadBook(item)
        try await waitUntil { store.book(id: item.id)?.localFileName != nil }

        let document = try EPUBParser.openCached(url: XCTUnwrap(harness.manager.localURL(for: store.live(item))))
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertTrue(document.isImageBasedManga)
        XCTAssertTrue(document.hasTextPages)
        XCTAssertFalse(document.isImageOnly)
        XCTAssertEqual(store.book(id: item.id)?.currentPage, 1)
        XCTAssertEqual(store.book(id: item.id)?.chapterProgress, 0.4)

        store.recordOpenedBookMetadata(
            bookId: item.id,
            totalPages: document.pageCount,
            direction: nil,
            isImageBook: document.isImageOnly,
        )
        XCTAssertEqual(store.book(id: item.id)?.chapterProgress, 0.4)

        let comic = try EPUBParser.open(url: harness.writeTemporaryFile(DownloadFixtures.cbz(.red)))
        XCTAssertTrue(comic.isImageOnly)
    }

    private func makeStore(_ item: MangaItem? = nil) -> LibraryStore {
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
        store.books = [item ?? harness.item]
        return store
    }
}
