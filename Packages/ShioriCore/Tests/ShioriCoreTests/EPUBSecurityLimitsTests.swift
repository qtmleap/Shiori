@testable import ShioriCore
import UIKit
import XCTest
import ZIPFoundation

/// P2-1: archives that inflate to far more than their size cannot exhaust memory, whichever code path reads them.
final class EPUBSecurityLimitsTests: XCTestCase {
    /// A valid image followed by zeros, which decoders ignore and deflate shrinks to almost nothing.
    private func paddedImage(byteCount: Int) -> Data {
        var data = EPUBFixtures.image("p.png").data
        data.append(Data(count: byteCount - data.count))
        return data
    }

    private func archive(_ entries: [EPUBFixtures.Entry], named name: String = "bomb.cbz") throws -> URL {
        let url = try writeArchive([], named: name)
        try FileManager.default.removeItem(at: url)
        let archive = try Archive(url: url, accessMode: .create)
        for entry in entries {
            try archive.addEntry(
                with: entry.path, type: .file, uncompressedSize: Int64(entry.data.count), compressionMethod: .deflate,
            ) { position, size in
                entry.data.subdata(in: Int(position) ..< min(Int(position) + size, entry.data.count))
            }
        }
        return url
    }

    func testPageAndCoverExtractionStopAtSixtyFourMegabytes() throws {
        XCTAssertEqual(EPUBParser.maxEntryBytes, 64 * 1024 * 1024)
        XCTAssertEqual(EPUBParser.maxArchiveTotalBytes, 2 * 1024 * 1024 * 1024)
        for (byteCount, isAccepted) in [(EPUBParser.maxEntryBytes, true), (EPUBParser.maxEntryBytes + 1, false)] {
            let url = try archive([("1.png", paddedImage(byteCount: byteCount))])
            XCTAssertLessThan(DownloadValidator.byteCount(of: url), 1 << 20, "the archive itself looks harmless")

            let document = try EPUBParser.open(url: url, persistMeta: false)
            XCTAssertEqual(document.extractData(at: "1.png", isForeground: true)?.count, isAccepted ? byteCount : nil)
            XCTAssertEqual(document.pageImage(at: 0) != nil, isAccepted)
            XCTAssertEqual(EPUBParser.extractCoverImageFast(from: url) != nil, isAccepted)

            let output = url.deletingLastPathComponent().appendingPathComponent("out.epub")
            func compress() throws {
                _ = try EPUBCompressor.compress(inputURL: url, outputURL: output, quality: .high)
            }
            if isAccepted {
                XCTAssertNoThrow(try compress())
            } else {
                XCTAssertThrowsError(try compress()) { XCTAssertEqual($0 as? EPUBExtractionLimitError, .entryTooLarge) }
            }
        }
    }

    func testCompressorLimitsTheWholeArchive() throws {
        let entries = (1 ... 4).map { (path: "\($0).txt", data: Data(count: 1000)) }
        let url = try archive(entries)
        let output = url.deletingLastPathComponent().appendingPathComponent("out.epub")
        func compress(entryBytes: Int, archiveBytes: Int) throws -> EPUBCompressor.Result {
            try EPUBCompressor.compress(
                inputURL: url, outputURL: output, quality: .high, displayProfile: nil,
                limits: .init(entryBytes: entryBytes, archiveBytes: archiveBytes), onProgress: nil,
            )
        }
        XCTAssertNoThrow(try compress(entryBytes: 1000, archiveBytes: 4000))
        XCTAssertThrowsError(try compress(entryBytes: 1000, archiveBytes: 3999)) {
            XCTAssertEqual($0 as? EPUBExtractionLimitError, .archiveTooLarge)
        }
        XCTAssertThrowsError(try compress(entryBytes: 999, archiveBytes: 4000)) {
            XCTAssertEqual($0 as? EPUBExtractionLimitError, .entryTooLarge)
        }
    }

    func testOversizedDownloadKeepsTheOriginalInsteadOfFailing() throws {
        let url = try archive([("1.png", EPUBFixtures.image("1.png").data), ("2.png", paddedImage(byteCount: (64 << 20) + 1))])
        let size = DownloadValidator.byteCount(of: url)
        try FileManager.default.createDirectory(at: StagedDownload.directory, withIntermediateDirectories: true)
        let job = DownloadProcessingJob(
            staged: StagedDownload(url: url, size: size),
            quality: .ultraCompact,
            displayProfile: nil,
            validate: { try DownloadValidator.validateBookFile(at: $0) },
        )
        XCTAssertEqual(try job.run { _ in }, ProcessedDownload(url: url, size: size, appliedQuality: .original))
        job.discardTemporaryFiles()
    }
}
