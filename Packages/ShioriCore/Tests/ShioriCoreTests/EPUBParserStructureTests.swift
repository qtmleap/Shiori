@testable import ShioriCore
import XCTest

/// Package structure: errors, paths, table of contents, image archives, covers and namespaces.
final class EPUBParserStructureTests: XCTestCase {
    private typealias Fixture = EPUBFixtures

    private func assertOpenFails(
        _ entries: [EPUBFixtures.Entry],
        with expected: EPUBParserError,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) throws {
        let url = try writeArchive(entries)
        XCTAssertThrowsError(try EPUBParser.open(url: url, persistMeta: false), file: file, line: line) { error in
            XCTAssertEqual(error as? EPUBParserError, expected, file: file, line: line)
        }
    }

    // MARK: Errors

    func testUnusableContainerThrowsMissingContainer() throws {
        let page = Fixture.image("1.png")
        for xml in ["", "<container><rootfiles/></container>", "<container><rootfile full-path=\"\"/></container>"] {
            try assertOpenFails([Fixture.text("META-INF/container.xml", xml), page], with: .missingContainer)
        }
    }

    func testMissingPackageDocumentThrowsMissingOPF() throws {
        try assertOpenFails([Fixture.container(), Fixture.image("1.png")], with: .missingOPF)
    }

    func testArchiveWithoutPagesThrowsEmptyBook() throws {
        try assertOpenFails([
            Fixture.image("__MACOSX/._1.png"),
            Fixture.image("__MACOSX/1.png"),
            Fixture.text(".DS_Store", "junk"),
            Fixture.text("chapter/.DS_Store", "junk"),
        ], with: .emptyBook)
        // Same for a well-formed package that resolves to nothing readable.
        try assertOpenFails([
            Fixture.container(),
            Fixture.opf(manifest: Fixture.item("p1", "gone.xhtml"), spine: "<itemref idref=\"p1\"/>"),
        ], with: .emptyBook)
    }

    // MARK: Paths

    func testNormalizePath() {
        let table = [
            "OEBPS/images/1.png": "OEBPS/images/1.png",
            "./OEBPS/./images/1.png": "OEBPS/images/1.png",
            "/OEBPS//images/1.png": "OEBPS/images/1.png",
            "OEBPS\\images\\1.png": "OEBPS/images/1.png",
            "OEBPS/text/../images/1.png": "OEBPS/images/1.png",
            "OEBPS\\text\\..\\images\\1.png": "OEBPS/images/1.png",
            // Never escapes the archive root.
            "../../1.png": "1.png",
            "OEBPS/../../../1.png": "1.png",
            "..": "",
            "": "",
        ]
        for (raw, expected) in table {
            XCTAssertEqual(EPUBParser.normalizePath(raw), expected, raw)
        }
    }

    func testReferencesResolveThroughRelativeBackslashAndPercentEncodedPaths() throws {
        let encoded = try XCTUnwrap("表紙 1.png".addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        XCTAssertFalse(encoded.contains("表"))
        let references = [
            ("../../OEBPS/images/a.png", "OEBPS/images/a.png"),
            ("../images/./b.png", "OEBPS/images/b.png"),
            ("..\\images\\c.png", "OEBPS/images/c.png"),
            ("../images/\(encoded)", "OEBPS/images/表紙 1.png"),
            ("../../../root.png", "root.png"),
        ]
        let expected = references.map(\.1)
        let chapter = try XCTUnwrap("第一話.xhtml".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed))

        let document = try openArchive([
            Fixture.container(opf: "./OEBPS/content.opf"),
            Fixture.opf(
                manifest: Fixture.item("p", "text/\(chapter)"),
                spine: "<itemref idref=\"p\"/>",
            ),
            Fixture.page("OEBPS/text/第一話.xhtml", references.map { "<img src=\"\($0.0)\"/>" }.joined()),
            Fixture.image("OEBPS/images/a.png"),
            Fixture.image("./OEBPS/images/b.png"),
            // Written by a Windows tool.
            Fixture.image("OEBPS\\images\\c.png"),
            Fixture.image("OEBPS/images/表紙 1.png"),
            Fixture.image("root.png"),
        ])

        XCTAssertEqual(document.imagePaths, expected)
        for index in expected.indices {
            XCTAssertNotNil(document.pageImage(at: index), expected[index])
        }
    }

    // MARK: Table of contents

    private let ncx = """
    <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>
    <navPoint id="n1"><navLabel><text> NCX One </text></navLabel><content src="../text/c1.xhtml"/>
    <navPoint id="n2"><navLabel><text>NCX Nested</text></navLabel><content src="../text/c2.xhtml#part"/></navPoint></navPoint>
    <navPoint id="n3"><navLabel><text>Dangling</text></navLabel><content src="../text/none.xhtml"/></navPoint>
    <navPoint id="n4"><navLabel><text> </text></navLabel><content src="../text/c1.xhtml"/></navPoint>
    </navMap></ncx>
    """

    private func bookWithTOC(manifest: String, _ extra: [EPUBFixtures.Entry]) throws -> EPUBDocument {
        try openArchive([
            Fixture.container(),
            Fixture.opf(
                manifest: Fixture.item("c0", "text/c0.xhtml") + Fixture.item("c1", "text/c1.xhtml")
                    + Fixture.item("c2", "text/c2.xhtml") + Fixture.item("ncx", "toc/toc.ncx", "application/x-dtbncx+xml")
                    + manifest,
                spine: "<itemref idref=\"c0\"/><itemref idref=\"c1\"/><itemref idref=\"c2\"/>",
            ),
            Fixture.page("OEBPS/text/c0.xhtml", "<p>zero</p>"),
            Fixture.page("OEBPS/text/c1.xhtml", "<p>one</p>"),
            Fixture.page("OEBPS/text/c2.xhtml", "<p>two</p>"),
            Fixture.text("OEBPS/toc/toc.ncx", ncx),
        ] + extra)
    }

    func testEPUB2ReadsNestedNCX() throws {
        let document = try bookWithTOC(manifest: "", [])
        XCTAssertEqual(document.toc.map(\.title), ["NCX One", "NCX Nested"])
        XCTAssertEqual(document.toc.map(\.pageIndex), [1, 2])
    }

    func testEPUB3NavigationDocumentWinsOverNCX() throws {
        let nav = """
        <nav epub:type="toc"><ol><li><a href="../text/c1.xhtml">Nav <b>One</b></a></li>
        <li><a href="../text/c2.xhtml#x">Nav Two</a></li><li><a href="../text/c2.xhtml">Nav Two</a></li>
        <li><a href="../text/none.xhtml">Dangling</a></li></ol></nav>
        """
        let document = try bookWithTOC(
            manifest: Fixture.item("nav", "nav/nav.xhtml", "application/xhtml+xml", "nav"),
            [Fixture.page("OEBPS/nav/nav.xhtml", nav)],
        )
        XCTAssertEqual(document.toc.map(\.title), ["Nav One", "Nav Two"])
        XCTAssertEqual(document.toc.map(\.pageIndex), [1, 2])
    }

    // MARK: Image archives

    func testImageArchiveUsesNaturalOrderWithoutHiddenFiles() throws {
        let document = try openArchive([
            Fixture.image("10.jpg"), Fixture.image("2.jpg"), Fixture.image("1.jpg"),
            Fixture.image(".0.jpg"), Fixture.image("__MACOSX/._1.jpg"), Fixture.image("__MACOSX/0.jpg"),
            Fixture.text("ComicInfo.xml", "<ComicInfo/>"),
        ])
        XCTAssertEqual(document.imagePaths, ["1.jpg", "2.jpg", "10.jpg"])
        XCTAssertEqual(document.metadata.coverImagePath, "1.jpg")
        XCTAssertNil(document.metadata.pageProgressionDirection, "the user's own reading direction applies")
        XCTAssertTrue(document.metadata.isFixedLayout)

        let chapters = try openArchive(["ch10/1.jpg", "ch2/10.jpg", "ch2/9.jpg"].map { Fixture.image($0) })
        XCTAssertEqual(chapters.imagePaths, ["ch2/9.jpg", "ch2/10.jpg", "ch10/1.jpg"])
    }

    // MARK: Cover

    /// Checks the opened document and the OPF-only fast path, which must agree.
    private func assertCover(
        metadata: String,
        propertyItem: Bool,
        path: String,
        width: CGFloat,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) throws {
        let url = try writeArchive([
            Fixture.container(),
            Fixture.opf(
                metadata: metadata,
                manifest: Fixture.item("first", "first.png", "image/png") + Fixture.item("named", "named.png", "image/png")
                    + Fixture.item("marked", "marked.png", "image/png", propertyItem ? "cover-image" : "")
                    + Fixture.item("p1", "p1.xhtml"),
                spine: "<itemref idref=\"p1\"/>",
            ),
            Fixture.page("OEBPS/p1.xhtml", "<img src=\"first.png\"/>"),
            Fixture.image("OEBPS/first.png", width: 10),
            Fixture.image("OEBPS/named.png", width: 20),
            Fixture.image("OEBPS/marked.png", width: 30),
        ])
        let document = try EPUBParser.open(url: url, persistMeta: false)
        XCTAssertEqual(document.metadata.coverImagePath, path, file: file, line: line)
        XCTAssertEqual(EPUBParser.extractCoverImageFast(from: url)?.size.width, width, file: file, line: line)
    }

    func testCoverPrecedence() throws {
        let named = "<meta name=\"cover\" content=\"named\"/>"
        try assertCover(metadata: named, propertyItem: true, path: "OEBPS/marked.png", width: 30)
        try assertCover(metadata: named, propertyItem: false, path: "OEBPS/named.png", width: 20)
        try assertCover(metadata: "", propertyItem: false, path: "OEBPS/first.png", width: 10)
        // A dangling cover reference falls through to the first page.
        let dangling = "<meta name=\"cover\" content=\"none\"/>"
        try assertCover(metadata: dangling, propertyItem: false, path: "OEBPS/first.png", width: 10)
    }

    // MARK: Namespace prefixes

    func testPrefixedContainerPackageAndNCXParseLikeUnprefixedOnes() throws {
        let opf = """
        <opf:package xmlns:opf="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" version="2.0">
        <opf:metadata><dc:title>Prefixed</dc:title><dc:creator>Writer</dc:creator><dc:language>ja</dc:language>
        <opf:meta name="cover" content="one"/><opf:meta property="rendition:layout">pre-paginated</opf:meta></opf:metadata>
        <opf:manifest>
        <opf:item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
        <opf:item id="p2" href="p2.xhtml" media-type="application/xhtml+xml"/>
        <opf:item id="extra" href="a.png" media-type="image/png"/>
        <opf:item id="one" href="m.png" media-type="image/png"/>
        <opf:item id="last" href="z.png" media-type="image/png"/>
        <opf:item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        </opf:manifest>
        <opf:spine toc="ncx" page-progression-direction="rtl"><opf:itemref idref="p2"/><opf:itemref idref="p1"/></opf:spine>
        </opf:package>
        """
        let url = try writeArchive([
            Fixture.text("META-INF/container.xml", """
            <c:container xmlns:c="urn:oasis:names:tc:opendocument:xmlns:container"><c:rootfiles>
            <c:rootfile full-path="content.opf"/></c:rootfiles></c:container>
            """),
            Fixture.text("content.opf", opf),
            Fixture.text("toc.ncx", """
            <n:ncx xmlns:n="http://www.daisy.org/z3986/2005/ncx/"><n:navMap><n:navPoint><n:navLabel><n:text>Start</n:text>
            </n:navLabel><n:content src="p1.xhtml"/></n:navPoint></n:navMap></n:ncx>
            """),
            Fixture.page("p1.xhtml", "<img src=\"m.png\"/>"),
            Fixture.page("p2.xhtml", "<img src=\"z.png\"/>"),
            Fixture.image("a.png", width: 10),
            Fixture.image("m.png", width: 20),
            Fixture.image("z.png", width: 30),
        ])

        let document = try EPUBParser.open(url: url, persistMeta: false)
        XCTAssertEqual(document.metadata.title, "Prefixed")
        XCTAssertEqual(document.metadata.author, "Writer")
        XCTAssertEqual(document.metadata.language, "ja")
        XCTAssertEqual(document.metadata.pageProgressionDirection, .rtl)
        XCTAssertTrue(document.metadata.isFixedLayout)
        XCTAssertEqual(document.imagePaths, ["z.png", "m.png"], "spine order, not the sorted fallback")
        XCTAssertEqual(document.toc.map(\.title), ["Start"])
        XCTAssertEqual(document.toc.map(\.pageIndex), [1])
        XCTAssertEqual(document.metadata.coverImagePath, "m.png")
        XCTAssertEqual(EPUBParser.extractCoverImageFast(from: url)?.size.width, 20)
    }
}
