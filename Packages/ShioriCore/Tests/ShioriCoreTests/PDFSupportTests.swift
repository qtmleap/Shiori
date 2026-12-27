import PDFKit
@testable import ShioriCore
import UIKit
import XCTest

final class PDFSupportTests: XCTestCase {
    private let white = [255, 255, 255]

    private func write(_ data: Data, named name: String = "book.pdf") throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func assertRed(_ color: [Int], _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(color[0] > 200 && color[1] < 80 && color[2] < 80, "\(color) \(message)", file: file, line: line)
    }

    private func pixelSize(_ image: UIImage) -> [Int] {
        [image.cgImage?.width ?? 0, image.cgImage?.height ?? 0]
    }

    // MARK: Detection

    func testPDFIsRecognizedByItsContent() throws {
        let pdf = PDFFixtures.document()
        XCTAssertTrue(try PDFDocumentReader.isPDF(at: write(pdf, named: "jf-1.epub")))
        XCTAssertTrue(try PDFDocumentReader.isPDF(at: write(Data("junk\n".utf8) + pdf)))
        XCTAssertFalse(try PDFDocumentReader.isPDF(at: write(DownloadFixtures.zip([("a.pdf", pdf)]), named: "a.pdf")))
        XCTAssertFalse(try PDFDocumentReader.isPDF(at: write(Data())))
        XCTAssertFalse(PDFDocumentReader.isPDF(at: URL(fileURLWithPath: "/nonexistent.pdf")))
    }

    func testDownloadedPDFIsValid() throws {
        // Downloads are always named like this.
        let url = try write(PDFFixtures.document(Array(repeating: PDFFixtures.portrait, count: 3)), named: "jf-1.epub")
        let info = try DownloadValidator.validateBookFile(at: url)
        XCTAssertEqual(info.pageCount, 3)
        XCTAssertTrue(info.isImageBook)
        XCTAssertNil(info.direction)
        XCTAssertEqual(info.sizeBytes, DownloadValidator.byteCount(of: url))
    }

    func testUnusablePDFsAreRejectedWithTheReason() throws {
        let locked = try PDFFixtures.edited(PDFFixtures.document(), options: [
            .userPasswordOption: "secret", .ownerPasswordOption: "owner",
        ])
        let table: [(Data, EPUBParserError)] = [
            (Data("%PDF-1.4\nnothing else".utf8), .unreadablePDF),
            (locked, .passwordProtectedPDF),
        ]
        for (data, expected) in table {
            let url = try write(data)
            XCTAssertThrowsError(try EPUBParser.open(url: url)) { XCTAssertEqual($0 as? EPUBParserError, expected) }
            XCTAssertThrowsError(try DownloadValidator.validateBookFile(at: url)) {
                XCTAssertEqual($0 as? DownloadValidationError, .invalidArchive(expected.localizedDescription))
            }
            XCTAssertNil(EPUBParser.extractCoverImageFast(from: url))
        }
    }

    // MARK: Contents

    func testMetadataPagesAndAspectRatios() async throws {
        let sizes = [PDFFixtures.portrait, PDFFixtures.spread, PDFFixtures.portrait]
        let document = try EPUBParser.open(url: write(PDFFixtures.document(sizes, title: " よつばと 3 ", author: "あずま")))

        XCTAssertEqual(document.metadata.title, "よつばと 3")
        XCTAssertEqual(document.metadata.author, "あずま")
        XCTAssertNil(document.metadata.pageProgressionDirection)
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertTrue(document.isImageOnly)
        XCTAssertEqual(document.coverPageIndex, 0)
        XCTAssertEqual(Set(document.imagePaths).count, 3)
        for (index, size) in sizes.enumerated() {
            XCTAssertEqual(try XCTUnwrap(document.pageAspectRatio(at: index)), size.width / size.height, accuracy: 0.001)
        }
        XCTAssertEqual(document.knownWidePageIndices(), [1], "known before anything is rendered")
        let detected = await document.detectWidePageIndicesHeaderOnly()
        XCTAssertEqual(detected, [1])
        XCTAssertNil(try EPUBParser.open(url: write(PDFFixtures.document(title: "  "))).metadata.title)
    }

    func testReadingDirectionIsTakenOnlyFromRightToLeftDocuments() throws {
        let table: [(String, ReadingDirection?)] = [
            ("/ViewerPreferences << /Direction /R2L >>", .rtl),
            ("/ViewerPreferences << /Direction /L2R >>", nil),
            ("", nil),
        ]
        for (catalog, expected) in table {
            let document = try EPUBParser.open(url: write(PDFFixtures.raw(catalog: catalog)))
            XCTAssertEqual(document.metadata.pageProgressionDirection, expected, catalog)
        }
    }

    // MARK: Rendering

    func testPagesAreRenderedUprightOnWhitePaperInTheRequestedSize() async throws {
        let document = try EPUBParser.open(url: write(PDFFixtures.document([PDFFixtures.portrait, PDFFixtures.spread])))
        let base = EPUBDocument.defaultPageMaxPixelDimension
        let loaded = await document.loadPageImage(at: 0)
        let page = try XCTUnwrap(loaded)
        XCTAssertEqual(pixelSize(page), [Int((base * 0.75).rounded()), Int(base)])
        XCTAssertEqual(page.cgImage?.alphaInfo, .noneSkipFirst, "opaque")
        try assertRed(page.color(atX: 0.1, y: 0.05))
        for (x, y) in [(0.9, 0.05), (0.1, 0.95), (0.9, 0.95), (0.5, 0.5)] {
            XCTAssertEqual(try page.color(atX: x, y: y), white, "\(x) \(y)")
        }
        XCTAssertTrue(document.cachedPageImage(at: 0) === page)

        let loadedThumbnail = await document.loadThumbnail(at: 1, maxDimension: 120)
        XCTAssertEqual(try pixelSize(XCTUnwrap(loadedThumbnail)), [120, 80])
        // A zoomed page is sharper, but never larger than any other zoomed page.
        let loadedZoom = await document.loadPageImage(at: 0, maxPixelDimension: 20_000)
        XCTAssertEqual(try pixelSize(XCTUnwrap(loadedZoom)), [3072, 4096])
        let outOfRange = await document.loadPageImage(at: 2)
        XCTAssertNil(outOfRange)
    }

    func testRotatedAndCroppedPagesAppearAsDisplayed() throws {
        let data = try PDFFixtures.edited(PDFFixtures.document()) { document in
            try XCTUnwrap(document.page(at: 0)).rotation = 90
            // Everything but the lowest quarter and the right third; PDF coordinates start at the lower left.
            try XCTUnwrap(document.page(at: 1)).setBounds(CGRect(x: 0, y: 100, width: 200, height: 300), for: .cropBox)
        }
        let document = try EPUBParser.open(url: write(data))

        XCTAssertEqual(try XCTUnwrap(document.pageAspectRatio(at: 0)), 4.0 / 3, accuracy: 0.001)
        XCTAssertEqual(document.knownWidePageIndices(), [0])
        let rotated = try XCTUnwrap(document.thumbnailImage(at: 0, maxDimension: 400))
        XCTAssertEqual(pixelSize(rotated), [400, 300])
        try assertRed(rotated.color(atX: 0.95, y: 0.1), "turned clockwise")
        XCTAssertEqual(try rotated.color(atX: 0.05, y: 0.1), white)

        XCTAssertEqual(try XCTUnwrap(document.pageAspectRatio(at: 1)), 2.0 / 3, accuracy: 0.001)
        let cropped = try XCTUnwrap(document.thumbnailImage(at: 1, maxDimension: 300))
        XCTAssertEqual(pixelSize(cropped), [200, 300])
        try assertRed(cropped.color(atX: 0.3, y: 0.2))
        XCTAssertEqual(try cropped.color(atX: 0.45, y: 0.2), white)
    }

    func testCoverIsTheFirstPage() throws {
        let url = try write(PDFFixtures.document([PDFFixtures.portrait, PDFFixtures.spread]))
        let cover = try XCTUnwrap(EPUBParser.extractCoverImageFast(from: url, maxPixelDimension: 200))
        XCTAssertEqual(pixelSize(cover), [150, 200])
        try assertRed(cover.color(atX: 0.1, y: 0.05))
        let large = try XCTUnwrap(EPUBParser.open(url: url).coverImage())
        XCTAssertEqual(large.size.width / large.size.height, 0.75, accuracy: 0.001)
    }

    func testOpenDocumentKeepsRenderingAfterItsFileWasReplaced() async throws {
        let url = try write(PDFFixtures.document(Array(repeating: PDFFixtures.portrait, count: 12)))
        let document = try EPUBParser.openCached(url: url)
        try PDFFixtures.document([PDFFixtures.spread], color: .blue).write(to: url, options: .atomic)
        // Concurrent, so that more than one handle is needed.
        let images = await withTaskGroup(of: UIImage?.self) { group in
            for index in 0 ..< 12 {
                group.addTask { await document.loadPageImage(at: index, isForeground: index % 2 == 0) }
            }
            return await group.reduce(into: [UIImage]()) {
                if let image = $1 {
                    $0.append(image)
                }
            }
        }
        XCTAssertEqual(images.count, 12)
        for image in images {
            try assertRed(image.color(atX: 0.1, y: 0.05))
        }

        EPUBParser.evictCachedDocument(for: url)
        XCTAssertEqual(try EPUBParser.openCached(url: url).pageCount, 1)
    }
}

/// PDFs on their way into the library.
@MainActor
final class PDFLibraryTests: LibrarySandboxTestCase {
    func testImportedPDFTakesItsMetadataAndSurvivesARelaunch() async throws {
        let sandbox = try makeSandbox()
        let store = await sandbox.launchAndLoad()
        let named = sandbox.directory.appendingPathComponent("よつばと 第3巻.pdf")
        // No title and the wrong extension.
        let misnamed = sandbox.directory.appendingPathComponent("Scan.epub")
        try PDFFixtures.document(title: "Titled 2", author: "Writer").write(to: named)
        try PDFFixtures.document(Array(repeating: PDFFixtures.portrait, count: 5)).write(to: misnamed)

        let summary = await store.importLocalBooks(from: [named, misnamed])

        XCTAssertNil(summary.firstErrorMessage)
        XCTAssertEqual(summary.imported.map(\.title), ["Titled 2", "Scan"])
        XCTAssertEqual(summary.imported.map(\.author), ["Writer", nil])
        XCTAssertEqual(summary.imported.map(\.totalPages), [2, 5])
        XCTAssertEqual(summary.imported.map(\.fileExtension), ["pdf", "pdf"])
        XCTAssertTrue(summary.imported.allSatisfy(\.isSupportedFormat))
        let relaunched = await sandbox.launchAndLoad()
        let book = try XCTUnwrap(relaunched.book(id: summary.imported[0].id))
        let url = try XCTUnwrap(relaunched.downloadManager.localURL(for: book))
        XCTAssertEqual(try EPUBParser.openCached(url: url).pageCount, 2)
    }

    func testPDFIsDownloadedUnchangedWhateverTheQuality() async throws {
        let harness = try DownloadHarness()
        defer { harness.tearDown() }
        let body = PDFFixtures.document()
        let url = try await harness.download(body: body, quality: .compact).get()
        XCTAssertEqual(try Data(contentsOf: url), body)
        XCTAssertEqual(harness.manager.lastCommittedQuality(for: harness.bookId), .original)
    }

    func testPDFIsNeverOptimized() async throws {
        let harness = try DownloadHarness()
        defer { harness.tearDown() }
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
        let body = PDFFixtures.document()
        // The server does not always tell the format.
        store.books = try [("known", "pdf"), ("unknown", "epub")].map { id, ext in
            try body.write(to: harness.booksDirectory.appendingPathComponent("\(id).epub"))
            harness.manager.registerLocalFile(named: "\(id).epub", bookId: id, sizeBytes: Int64(body.count))
            return MangaItem(id: id, title: id, source: .jellyfin, localFileName: "\(id).epub", fileExtension: ext)
        }
        XCTAssertEqual(store.optimizableBooks(for: .compact).map(\.id), ["unknown"])
        XCTAssertEqual(store.unoptimizedDownloadedBookCount, 1)

        let summary = await store.optimizeDownloadedBooks(quality: .compact)

        XCTAssertEqual(summary, .init(unchangedCount: 1))
        for id in ["known", "unknown"] {
            let url = harness.booksDirectory.appendingPathComponent("\(id).epub")
            XCTAssertEqual(try Data(contentsOf: url), body, id)
        }
    }
}
