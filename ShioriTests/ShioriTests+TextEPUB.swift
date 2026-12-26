import ShioriCore
import UIKit
import XCTest

extension ShioriTests {
    func testTextOnlyEPUBPreservesParagraphsLineBreaksAndRuby() throws {
        let chapter1 = TextEPUBFixture.xhtml(title: "Book Title", body: """
        <h1>第一章　始まり</h1>
        <p>　吾輩は<ruby>猫<rp>（</rp><rt>ねこ</rt><rp>）</rp></ruby>である。</p>
        <p>名前は
        まだ無い。</p>
        <p><br/></p>
        <p>一行目<br/>二行目</p>
        <p style="display: none">隠し文字</p>
        """)
        let chapter2 = TextEPUBFixture.xhtml(title: "Book Title", body: """
        <div><p>Hello   world,
          again.</p><p>Second &amp; last.</p></div>
        """)
        let url = try TextEPUBFixture.write(files: [
            "OEBPS/ch1.xhtml": Data(chapter1.utf8),
            "OEBPS/ch2.xhtml": Data(chapter2.utf8),
        ], spine: ["ch1.xhtml", "ch2.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }

        let document = try EPUBParser.open(url: url)
        XCTAssertFalse(document.metadata.isFixedLayout)
        XCTAssertEqual(document.pages.map(\.content), [
            .text(
                title: "第一章　始まり",
                body: "　吾輩は猫である。\n名前はまだ無い。\n\n一行目\n二行目",
                rubyAnnotations: [EPUBRubyAnnotation(location: 4, length: 1, reading: "ねこ")],
            ),
            .text(title: nil, body: "Hello world, again.\nSecond & last."),
        ])
        XCTAssertEqual(document.toc.map(\.pageIndex), [0, 1])

        let reopened = try EPUBParser.open(url: url)
        XCTAssertEqual(reopened.pages, document.pages, "Persisted structure cache must round-trip text pages")
    }

    func testMixedEPUBKeepsProseAndIllustrationsInReadingOrder() throws {
        let cover = TextEPUBFixture.xhtml(title: "Cover", body: """
        <div><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 40 60">
        <title>Cover page</title><image width="40" height="60" xlink:href="images/cover.png"/></svg></div>
        """)
        let chapter = TextEPUBFixture.xhtml(title: "Book Title", body: """
        <h2>Chapter One</h2>
        <p>Before the picture.</p>
        <div class="illust"><img src="images/illust1.png" alt="Illustration"/></div>
        <p>After <img class="gaiji" src="images/gaiji.png" alt="※"/> glyph.</p>
        <p><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 40 60">
        <image width="40" height="60" xlink:href="images/illust2.png"/></svg></p>
        <p>The end.</p>
        <p><img src="images/plate.png" alt="Plate"/><br/>Figure 1</p>
        """)
        let png = TextEPUBFixture.pngData()
        let url = try TextEPUBFixture.write(files: [
            "OEBPS/cover.xhtml": Data(cover.utf8),
            "OEBPS/ch1.xhtml": Data(chapter.utf8),
            "OEBPS/images/cover.png": png,
            "OEBPS/images/illust1.png": png,
            "OEBPS/images/illust2.png": png,
            "OEBPS/images/gaiji.png": png,
            "OEBPS/images/plate.png": png,
        ], spine: ["cover.xhtml", "ch1.xhtml"], coverImage: "images/cover.png")
        defer { try? FileManager.default.removeItem(at: url) }

        let document = try EPUBParser.open(url: url)
        XCTAssertFalse(document.metadata.isFixedLayout)
        XCTAssertEqual(document.pages.map(\.content), [
            .image(archivePath: "OEBPS/images/cover.png"),
            .text(title: "Chapter One", body: "Before the picture."),
            .image(archivePath: "OEBPS/images/illust1.png"),
            .text(title: nil, body: "After ※ glyph."),
            .image(archivePath: "OEBPS/images/illust2.png"),
            .text(title: nil, body: "The end."),
            // An image separated from its caption by <br> is an illustration, not an inline glyph.
            .image(archivePath: "OEBPS/images/plate.png"),
            .text(title: nil, body: "Figure 1"),
        ])
        XCTAssertEqual(document.coverPageIndex, 0)
        XCTAssertEqual(document.toc.map(\.pageIndex), [0, 1])
        XCTAssertNotNil(document.pageImage(at: 2))

        let reopened = try EPUBParser.open(url: url)
        XCTAssertEqual(reopened.pages, document.pages)
    }

    func testImageOnlyMangaEPUBsProduceNoPhantomTextPages() throws {
        let png = TextEPUBFixture.pngData()
        var files: [String: Data] = [:]
        var spine: [String] = []
        for index in 1 ... 3 {
            // Head <title>, SVG <title>/<desc> and alt text must never become text pages.
            let page = TextEPUBFixture.xhtml(title: "Page \(index)", body: """
            <div class="main"><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
            viewBox="0 0 40 60"><title>p\(index)</title><desc>scan</desc>
            <image width="40" height="60" xlink:href="images/p\(index).png"/></svg></div>
            <img src="images/missing.png" alt="ghost"/>
            """)
            files["OEBPS/p\(index).xhtml"] = Data(page.utf8)
            files["OEBPS/images/p\(index).png"] = png
            spine.append("p\(index).xhtml")
        }
        let expected: [EPUBPageContent] = (1 ... 3).map { .image(archivePath: "OEBPS/images/p\($0).png") }

        for fixedLayout in [true, false] {
            let url = try TextEPUBFixture.write(files: files, spine: spine, fixedLayout: fixedLayout)
            defer { try? FileManager.default.removeItem(at: url) }
            let document = try EPUBParser.open(url: url)
            XCTAssertEqual(document.pages.map(\.content), expected, "fixedLayout=\(fixedLayout)")
            XCTAssertTrue(document.metadata.isFixedLayout)
        }

        // Fixed-layout pages with stray captions stay image-only (regex fast path, no DOM text extraction).
        files["OEBPS/p1.xhtml"] = Data(TextEPUBFixture.xhtml(title: "P", body: """
        <p class="hidden-caption">表紙</p><img src="images/p1.png" alt="cover"/>
        """).utf8)
        let fixedURL = try TextEPUBFixture.write(files: files, spine: spine, fixedLayout: true)
        defer { try? FileManager.default.removeItem(at: fixedURL) }
        XCTAssertEqual(try EPUBParser.open(url: fixedURL).pages.map(\.content), expected)
    }
}

// MARK: - In-memory EPUB fixture (stored ZIP, no third-party dependency)

enum TextEPUBFixture {
    static func xhtml(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>\(title)</title></head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    static func pngData() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60), format: format).image { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        return image.pngData() ?? Data()
    }

    static func write(
        files: [String: Data],
        spine: [String],
        fixedLayout: Bool = false,
        coverImage: String? = nil,
    ) throws -> URL {
        var manifest: [String] = []
        for (index, href) in spine.enumerated() {
            manifest.append(#"<item id="s\#(index)" href="\#(href)" media-type="application/xhtml+xml"/>"#)
        }
        let imagePaths = files.keys.filter { $0.hasSuffix(".png") }.sorted()
        for (index, path) in imagePaths.enumerated() {
            let href = String(path.dropFirst("OEBPS/".count))
            let props = href == coverImage ? #" properties="cover-image""# : ""
            manifest.append(#"<item id="i\#(index)" href="\#(href)" media-type="image/png"\#(props)/>"#)
        }
        let navLinks = spine.enumerated().map { #"<li><a href="\#($1)">Section \#($0 + 1)</a></li>"# }.joined()
        let nav = #"<html xmlns="http://www.w3.org/1999/xhtml"><body><nav epub:type="toc"><ol>\#(navLinks)</ol></nav></body></html>"#
        manifest.append(#"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#)
        let layoutMeta = fixedLayout ? #"<meta property="rendition:layout">pre-paginated</meta>"# : ""
        let itemrefs = spine.indices.map { #"<itemref idref="s\#($0)"/>"# }.joined()
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">test</dc:identifier>
        <dc:title>Fixture</dc:title><dc:language>ja</dc:language>\(layoutMeta)</metadata>
        <manifest>\(manifest.joined())</manifest><spine>\(itemrefs)</spine></package>
        """
        let container = """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """
        var entries: [(String, Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/nav.xhtml", Data(nav.utf8)),
        ]
        entries += files.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("text_epub_\(UUID().uuidString).epub")
        try StoredZIPWriter.archive(entries).write(to: url)
        return url
    }
}

/// Also builds the synthetic comic archives of the reader journey tests.
enum StoredZIPWriter {
    private static let crcTable: [UInt32] = (0 ..< 256).map { seed in
        var crc = UInt32(seed)
        for _ in 0 ..< 8 {
            crc = crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1
        }
        return crc
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func archive(_ entries: [(String, Data)]) -> Data {
        var output = Data()
        var central = Data()
        for (name, data) in entries {
            let nameBytes = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(output.count)
            output.appendLE(UInt32(0x0403_4B50))
            output.appendCommonHeader(crc: crc, size: UInt32(data.count), nameLength: UInt16(nameBytes.count))
            output.append(nameBytes)
            output.append(data)

            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(20))
            central.appendCommonHeader(crc: crc, size: UInt32(data.count), nameLength: UInt16(nameBytes.count))
            central.appendLE(UInt16(0)) // comment length
            central.appendLE(UInt16(0)) // disk number
            central.appendLE(UInt16(0)) // internal attributes
            central.appendLE(UInt32(0)) // external attributes
            central.appendLE(offset)
            central.append(nameBytes)
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        output.appendLE(UInt32(0x0605_4B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(central.count))
        output.appendLE(centralOffset)
        output.appendLE(UInt16(0))
        return output
    }
}

extension Data {
    fileprivate mutating func appendLE(_ value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    /// Version-needed through extra-field length (shared by local and central headers), method = stored.
    fileprivate mutating func appendCommonHeader(crc: UInt32, size: UInt32, nameLength: UInt16) {
        appendLE(UInt16(20)) // version needed
        appendLE(UInt16(0)) // flags
        appendLE(UInt16(0)) // method: stored
        appendLE(UInt16(0)) // mod time
        appendLE(UInt16(0x21)) // mod date: 1980-01-01
        appendLE(crc)
        appendLE(size) // compressed size
        appendLE(size) // uncompressed size
        appendLE(nameLength)
        appendLE(UInt16(0)) // extra length
    }
}
