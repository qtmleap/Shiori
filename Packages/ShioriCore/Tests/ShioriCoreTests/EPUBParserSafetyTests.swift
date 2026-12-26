@testable import ShioriCore
import UIKit
import XCTest
import ZIPFoundation

/// Malformed archives must fail (or open) cleanly instead of trapping.
final class EPUBParserSafetyTests: XCTestCase {
    private let containerPath = "META-INF/container.xml"

    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("epub-safety-\(UUID().uuidString).epub")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func assertUnreadable(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try EPUBParser.open(url: url, persistMeta: false), file: file, line: line) { error in
            XCTAssertEqual(error as? EPUBParserError, .unreadableArchive, file: file, line: line)
        }
        XCTAssertNil(EPUBParser.extractCoverImageFast(from: url), file: file, line: line)
    }

    private func bookEntries() -> [(path: String, data: Data)] {
        let container = """
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles>
        <rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="3.0">
        <metadata><dc:title>Huge</dc:title></metadata><manifest>
        <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
        <item id="img" href="cover.png" media-type="image/png" properties="cover-image"/>
        </manifest><spine><itemref idref="p1"/></spine></package>
        """
        let page = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><img src=\"cover.png\"/></body></html>"
        return [
            (containerPath, Data(container.utf8)),
            ("content.opf", Data(opf.utf8)),
            ("p1.xhtml", Data(page.utf8)),
            ("cover.png", DownloadFixtures.png(.red)),
        ]
    }

    func testHugeDeclaredZIP64ContainerSizeIsNotTrusted() throws {
        for declaredSize in [UInt64(1) << 63, .max] {
            let url = try write(HandBuiltZIP.data(bookEntries(), declaredSizes: [containerPath: declaredSize]))
            // Guards the fixture: the parser must really be handed the oversized value.
            let entry = try XCTUnwrap(Archive(url: url, accessMode: .read)[containerPath])
            XCTAssertEqual(entry.uncompressedSize, declaredSize)

            // The stored bytes are intact, so the book still opens.
            let document = try EPUBParser.open(url: url, persistMeta: false)
            XCTAssertEqual(document.metadata.title, "Huge")
            XCTAssertEqual(document.pages.count, 1)
            XCTAssertNotNil(EPUBParser.extractCoverImageFast(from: url))
        }
    }

    func testTextEntryInflatingPastTheCapIsRejected() throws {
        let path = "bomb.xhtml"
        // Several read chunks long, while the header claims a single byte.
        let content = String(repeating: "a", count: 100_000)
        let url = try write(HandBuiltZIP.data([(path, Data(content.utf8))], declaredSizes: [path: 1]))
        let archive = try Archive(url: url, accessMode: .read)
        let lookup = try [path: XCTUnwrap(archive[path])]

        XCTAssertEqual(
            EPUBParser.extractString(from: archive, lookup: lookup, path: path, maxBytes: content.utf8.count),
            content,
        )
        XCTAssertNil(
            EPUBParser.extractString(from: archive, lookup: lookup, path: path, maxBytes: content.utf8.count - 1),
        )
    }

    func testTruncatedArchiveThrowsUnreadable() throws {
        let intact = HandBuiltZIP.data(bookEntries())
        XCTAssertNoThrow(try EPUBParser.open(url: write(intact), persistMeta: false))

        try assertUnreadable(write(intact.prefix(intact.count / 2)))
        try assertUnreadable(write(intact.dropLast()))
    }

    func testZeroByteFileThrowsUnreadable() throws {
        try assertUnreadable(write(Data()))
    }
}

/// Writes stored (uncompressed) entries whose declared uncompressed size may lie; larger values use ZIP64 fields.
private enum HandBuiltZIP {
    static func data(_ entries: [(path: String, data: Data)], declaredSizes: [String: UInt64] = [:]) -> Data {
        var body = Data()
        var directory = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let offset = UInt32(body.count)
            let storedSize = UInt32(entry.data.count)
            let declared = declaredSizes[entry.path] ?? UInt64(storedSize)
            let isZIP64 = declared >= UInt64(UInt32.max)

            body.append(UInt32(0x0403_4B50)) // local file header
            body.append(contentsOf: [20, 0, 0, 0, 0, 0, 0, 0, 0, 0]) // version, flags, stored, time, date
            body.append(UInt32(0)) // CRC-32 (the parser does not verify it)
            body.append(storedSize)
            body.append(storedSize)
            body.append(UInt16(name.count))
            body.append(UInt16(0))
            body.append(name)
            body.append(entry.data)

            directory.append(UInt32(0x0201_4B50)) // central directory header
            directory.append(UInt16(45))
            directory.append(UInt16(45))
            directory.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0]) // flags, stored, time, date
            directory.append(UInt32(0))
            directory.append(storedSize)
            directory.append(isZIP64 ? .max : UInt32(declared))
            directory.append(UInt16(name.count))
            directory.append(UInt16(isZIP64 ? 12 : 0))
            directory.append(contentsOf: [UInt8](repeating: 0, count: 10)) // comment, disk, attributes
            directory.append(offset)
            directory.append(name)
            if isZIP64 {
                directory.append(UInt16(0x0001))
                directory.append(UInt16(8))
                directory.append(declared)
            }
        }
        var end = Data()
        end.append(UInt32(0x0605_4B50)) // end of central directory
        end.append(UInt32(0))
        end.append(UInt16(entries.count))
        end.append(UInt16(entries.count))
        end.append(UInt32(directory.count))
        end.append(UInt32(body.count))
        end.append(UInt16(0))
        return body + directory + end
    }
}

extension Data {
    fileprivate mutating func append(_ value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
