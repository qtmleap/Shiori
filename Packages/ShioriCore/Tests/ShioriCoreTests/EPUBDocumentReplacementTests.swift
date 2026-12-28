@testable import ShioriCore
import XCTest

/// UT-P1-10: a book file replaced while, before or after it is opened never mixes two versions.
final class EPUBDocumentReplacementTests: XCTestCase {
    private typealias Fixture = EPUBFixtures

    private func pages(_ prefix: String, count: Int = 3, width: Int = 40) -> [EPUBFixtures.Entry] {
        (0 ..< count).map { Fixture.image(String(format: "\(prefix)%02d.png", $0), width: width) }
    }

    private func paths(_ prefix: String, count: Int = 3) -> [String] {
        (0 ..< count).map { String(format: "\(prefix)%02d.png", $0) }
    }

    /// Renames a new file over `url`, like a finished download or optimization does.
    private func replace(_ url: URL, with entries: [EPUBFixtures.Entry]) throws {
        try DownloadFixtures.zip(entries).write(to: url, options: .atomic)
    }

    private func storedImagePaths(for url: URL) throws -> [String?]? {
        try EPUBMetaStore.load(fingerprint: XCTUnwrap(EPUBFileFingerprint(url: url)))?.pages.map(\.imagePath)
    }

    // MARK: Before / after opening

    /// Same path, size and modification date: only the inode tells the two files apart.
    func testReplacementWithIdenticalSizeAndDateIsParsedAgain() throws {
        let url = try writeArchive(pages("a"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let before = try XCTUnwrap(EPUBFileFingerprint(url: url))
        let original = try EPUBParser.open(url: url)
        XCTAssertEqual(try storedImagePaths(for: url), paths("a"))

        try replace(url, with: pages("b"))
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)

        // The same `URL` value is reused, so a stale resource cache would show here.
        let after = try XCTUnwrap(EPUBFileFingerprint(url: url))
        XCTAssertEqual(after.size, before.size)
        XCTAssertEqual(after.modifiedAt, before.modifiedAt)
        XCTAssertNotEqual(after, before)
        XCTAssertNil(try storedImagePaths(for: url), "the old record matched the new file")
        XCTAssertEqual(try EPUBParser.open(url: url).imagePaths, paths("b"))
        XCTAssertEqual(original.imagePaths, paths("a"))
    }

    /// Several pages load at once, so the document wants more file handles than the one it was opened with.
    func testOpenDocumentKeepsReadingTheFileItWasOpenedWith() throws {
        let count = 24
        let url = try writeArchive(pages("a", count: count, width: 40))
        let document = try EPUBParser.openCached(url: url)
        defer { EPUBParser.evictCachedDocument(for: url) }

        try replace(url, with: pages("b", count: count, width: 90))
        EPUBParser.evictCachedDocument(for: url)

        let widths = LockedWidths()
        DispatchQueue.concurrentPerform(iterations: count) { index in
            widths.append(document.pageImage(at: index)?.size.width)
        }
        XCTAssertEqual(widths.values, Array(repeating: 40, count: count))

        // The late scan of the old document must not describe the new file.
        _ = document.detectWidePageIndices()
        XCTAssertNil(try storedImagePaths(for: url))
        let reopened = try EPUBParser.openCached(url: url)
        XCTAssertEqual(reopened.imagePaths, paths("b", count: count))
        XCTAssertEqual(reopened.pageImage(at: 0)?.size.width, 90)
        XCTAssertEqual(reopened.detectWidePageIndices().count, count, "90 x 60 pages are wide")
    }

    // MARK: While opening

    func testReplacementWhileOpeningNeverPersistsTheOldStructure() throws {
        for isAlreadyCached in [false, true] {
            let url = try writeArchive(pages("a"))
            if isAlreadyCached {
                _ = try EPUBParser.open(url: url)
            }

            let document = try EPUBParser.open(url: url, persistMeta: true) {
                try replace(url, with: pages("b", count: 5, width: 90))
            }

            XCTAssertEqual(document.imagePaths, paths("a"), "cached: \(isAlreadyCached)")
            XCTAssertEqual(document.pageImage(at: 2)?.size.width, 40)
            XCTAssertNil(document.fingerprint)
            // A completed spread scan persists too.
            _ = document.detectWidePageIndices()
            XCTAssertNil(try storedImagePaths(for: url), "the new file got the old structure")

            XCTAssertEqual(try EPUBParser.open(url: url).imagePaths, paths("b", count: 5))
            XCTAssertEqual(try storedImagePaths(for: url), paths("b", count: 5))
        }
    }

    func testUndisturbedOpenPersistsItsStructure() throws {
        let url = try writeArchive(pages("a"))
        let document = try EPUBParser.open(url: url, persistMeta: true, didOpenArchive: {})
        XCTAssertEqual(document.fingerprint, EPUBFileFingerprint(url: url))
        XCTAssertEqual(try storedImagePaths(for: url), paths("a"))
    }

    // MARK: Stale records

    func testRecordNamingMissingImagesFallsBackToAFullParse() throws {
        let url = try writeArchive(pages("a"))
        _ = try EPUBParser.open(url: url)
        let fingerprint = try XCTUnwrap(EPUBFileFingerprint(url: url))
        var record = try XCTUnwrap(EPUBMetaStore.load(fingerprint: fingerprint))
        record.title = "from the cache"

        // Control: a record that fits the archive is used, whatever the case of its paths.
        for matching in ["A01.PNG", "./a01.png"] {
            record.pages[1].imagePath = matching
            EPUBMetaStore.save(record, fingerprint: fingerprint)
            XCTAssertEqual(try EPUBParser.open(url: url).metadata.title, "from the cache")
        }

        for missing in ["gone.png", "", nil] {
            record.pages[2].imagePath = missing
            EPUBMetaStore.save(record, fingerprint: fingerprint)

            let document = try EPUBParser.open(url: url)
            XCTAssertNil(document.metadata.title, "\(missing ?? "nil"): the stale record was used")
            XCTAssertEqual(document.imagePaths, paths("a"))
            XCTAssertEqual(try storedImagePaths(for: url), paths("a"), "the stale record was not replaced")
        }
    }
}

private final class LockedWidths: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CGFloat?] = []

    var values: [CGFloat?] {
        lock.withLock { storage }
    }

    func append(_ width: CGFloat?) {
        lock.withLock { storage.append(width) }
    }
}
