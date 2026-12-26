@testable import ShioriCore
import SwiftSoup
import XCTest

/// Reading-order text and illustrations of one XHTML chapter.
final class XHTMLContentWalkerTests: XCTestCase {
    private func segments(_ body: String) throws -> [XHTMLContentSegment] {
        let document = try SwiftSoup.parse("<html><head><title>Not content</title></head><body>\(body)</body></html>")
        return XHTMLContentWalker.segments(of: document, baseDir: "OEBPS") { $0.hasPrefix("OEBPS/img/") }
    }

    private func text(_ body: String, file: StaticString = #filePath, line: UInt = #line) throws -> String? {
        let result = try segments(body)
        XCTAssertEqual(result.count, 1, "expected one text segment", file: file, line: line)
        guard case let .text(title, content, _)? = result.first else { return nil }
        XCTAssertNil(title, file: file, line: line)
        return content
    }

    func testHiddenNodesAreExcluded() throws {
        XCTAssertEqual(try text("""
        <p>Shown</p><p style="display:none">A</p><p style="color:red; DISPLAY : none ;">B</p><div hidden="hidden"><p>C</p></div>
        <p style="visibility: hidden">D</p><script>E</script><style>F</style><!-- G --><p>Also <span hidden>H</span>shown</p>
        """), "Shown\nAlso shown")
        // Hidden illustrations are no pages either.
        XCTAssertEqual(try segments("<div style=\"display:none\"><img src=\"img/a.png\"/></div>"), [])
    }

    func testInlineGaijiStaysInsideItsParagraph() throws {
        XCTAssertEqual(try text("<p>彼は<img class=\"gaiji\" src=\"img/g.png\" alt=\"髙\"/>橋だ</p>"), "彼は髙橋だ")
        XCTAssertEqual(try text("<p><img src=\"img/g.png\" alt=\"※\"/>印の行</p>"), "※印の行", "text follows on the same line")
        XCTAssertEqual(try text("<p>前<span><img src=\"img/g.png\"/></span>後</p>"), "前後", "no alt text")
    }

    func testStandaloneIllustrationsSplitTheTextInReadingOrder() throws {
        XCTAssertEqual(try segments("""
        <p>Before</p><p><img src="img/a.png"/><br/>Figure 1</p><p><img src="missing.png"/></p>
        <svg viewBox="0 0 1 1"><title>no</title><image xlink:href="img/b.png"/></svg><p>After</p>
        """), [
            .text(title: nil, body: "Before"),
            .image(archivePath: "OEBPS/img/a.png"),
            .text(title: nil, body: "Figure 1"),
            .image(archivePath: "OEBPS/img/b.png"),
            .text(title: nil, body: "After"),
        ])
    }

    func testOnlyALeadingHeadingBecomesTheTitle() throws {
        XCTAssertEqual(
            try segments("<h1>第一章<br/>旅立ち</h1><p>本文</p><h2>第二節</h2><p>続き</p>"),
            [.text(title: "第一章 旅立ち", body: "本文\n第二節\n続き")],
        )
        XCTAssertEqual(try segments("<p>Intro</p><h1>Late</h1>"), [.text(title: nil, body: "Intro\nLate")])
        XCTAssertEqual(
            try segments("<h1><img src=\"img/logo.png\"/></h1><p>Body</p>"),
            [.image(archivePath: "OEBPS/img/logo.png"), .text(title: nil, body: "Body")],
        )
    }

    func testPreformattedTextKeepsSpacesAndLines() throws {
        XCTAssertEqual(try text("<p>a   b\n c</p><pre>if x {\n    y  z\n}</pre><p>d  e</p>"), "a b c\nif x {\n    y  z\n}\nd e")
    }

    func testSourceLineBreaksBetweenJapaneseCharactersAreNotSpaces() throws {
        XCTAssertEqual(try text("<p>吾輩は\n    猫で\r\n\tある。</p>"), "吾輩は猫である。")
        XCTAssertEqual(try text("<p>hello\n    world</p>"), "hello world")
        XCTAssertEqual(try text("<p>名前 は</p>"), "名前 は", "a plain space is kept")
        XCTAssertEqual(try text("<p>\u{3000}字下げ</p><p>一<br/>二</p><p><br/></p><p>三</p>"), "\u{3000}字下げ\n一\n二\n\n三")
    }
}
