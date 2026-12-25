@testable import ShioriCore
import SwiftSoup
import XCTest

/// P1-8: furigana is kept as annotations of the plain text.
final class RubyExtractionTests: XCTestCase {
    private func ruby(_ location: Int, _ length: Int, _ reading: String) -> EPUBRubyAnnotation {
        EPUBRubyAnnotation(location: location, length: length, reading: reading)
    }

    private func segments(_ body: String) throws -> [XHTMLContentSegment] {
        let document = try SwiftSoup.parse("<html><body>\(body)</body></html>")
        return XHTMLContentWalker.segments(of: document, baseDir: "OEBPS") { $0.hasPrefix("OEBPS/img/") }
    }

    private func assertText(
        _ html: String,
        _ body: String,
        _ rubies: [EPUBRubyAnnotation],
        file: StaticString = #filePath,
        line: UInt = #line,
    ) throws {
        XCTAssertEqual(try segments(html), [.text(title: nil, body: body, rubyAnnotations: rubies)], file: file, line: line)
    }

    func testRubyAnnotationsArePreservedAndRpDropped() throws {
        try assertText(
            "<p><ruby>漢字<rp>(</rp><rt>かんじ</rt><rp>)</rp></ruby>です</p>",
            "漢字です", [ruby(0, 2, "かんじ")],
        )
    }

    func testInterleavedAndTabularPairs() throws {
        let perCharacter = [ruby(0, 1, "とう"), ruby(1, 1, "きょう")]
        for html in [
            "<ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby>",
            "<ruby>東<rp>（</rp><rt>とう</rt><rp>）</rp>京<rp>（</rp><rt>きょう</rt><rp>）</rp></ruby>",
            "<ruby><rb>東</rb><rb>京</rb><rt>とう</rt><rt>きょう</rt></ruby>",
            "<ruby><rb>東</rb><rt>とう</rt><rb>京</rb><rt>きょう</rt></ruby>",
            "<ruby><rb>東</rb><rb>京</rb><rtc><rt>とう</rt><rt>きょう</rt></rtc></ruby>",
            "<ruby>\n  <rb>東</rb>\n  <rb>京</rb>\n  <rt> とう </rt>\n  <rt>\nきょう</rt>\n</ruby>",
        ] {
            try assertText("<p>\(html)</p>", "東京", perCharacter)
        }
        // One reading for several bases, and more readings than bases.
        try assertText("<p><ruby><rb>東</rb><rb>京</rb><rt>とうきょう</rt></ruby></p>", "東京", [ruby(0, 2, "とうきょう")])
        try assertText("<p><ruby>東京<rt>とう</rt><rt>きょう</rt></ruby></p>", "東京", [ruby(0, 2, "とうきょう")])
        // The second container is the other side of the base.
        try assertText("<p><ruby>東京<rtc>とうきょう</rtc><rtc>Tokyo</rtc></ruby></p>", "東京", [ruby(0, 2, "とうきょう")])
        // A base may be left without a reading.
        try assertText("<p><ruby>送<rt>おく</rt>り<rt></rt>仮名<rt>がな</rt></ruby></p>", "送り仮名", [ruby(0, 1, "おく"), ruby(2, 2, "がな")])
    }

    func testOffsetsAreUTF16UnitsOfTheWholeBody() throws {
        try assertText(
            "<p>\u{3000}𠮷野家の<ruby>𠮷<rt>よし</rt></ruby></p><p><br/></p>"
                + "<p>a <ruby>b<rt>c</rt></ruby> d<br/><ruby>終<rt>おわ</rt></ruby>り</p>", "\u{3000}𠮷野家の𠮷\n\na b d\n終り",
            [ruby(6, 2, "よし"), ruby(12, 1, "c"), ruby(16, 1, "おわ")],
        )
        try assertText("<p>x</p>\n<pre>a\n  <ruby>漢<rt>かん</rt></ruby></pre>", "x\na\n  漢", [ruby(6, 1, "かん")])
    }

    func testMarkupInsideBaseAndReading() throws {
        try assertText(
            "<p><ruby><span>漢</span><em>字</em><rt><span>かん</span>じ</rt></ruby></p>", "漢字", [ruby(0, 2, "かんじ")],
        )
        try assertText(
            "<p><ruby><img class=\"gaiji\" src=\"img/g.png\" alt=\"髙\"/>橋<rt>たかはし</rt></ruby></p>",
            "髙橋", [ruby(0, 2, "たかはし")],
        )
        try assertText("<p><ruby>漢<rt style=\"display:none\">かん</rt></ruby></p>", "漢", [])
    }

    func testRubyWithoutAUsableBaseKeepsTheText() throws {
        try assertText("<p>本文<ruby><rt>よみ</rt></ruby></p>", "本文", [])
        try assertText("<p><ruby>上<br/>下<rt>じょうげ</rt></ruby></p>", "上\n下", [])
        try assertText("<p><ruby>漢</ruby>字</p>", "漢字", [])
        try assertText("<p>字<rt>stray</rt></p>", "字", [])
        // The page ends inside the base.
        let split = try segments("<div><ruby>前<div><img src=\"img/a.png\"/></div>後<rt>ぜんご</rt></ruby></div>")
        XCTAssertTrue(split.allSatisfy { segment in
            guard case let .text(_, _, rubies) = segment else { return true }
            return rubies.isEmpty
        })
        XCTAssertEqual(split.count, 3)
    }

    func testHeadingTitleHasNoReadings() throws {
        XCTAssertEqual(
            try segments("<h1><ruby>第一章<rt>だいいっしょう</rt></ruby></h1><p><ruby>朝<rt>あさ</rt></ruby></p>"
                + "<h2><ruby>夜<rt>よる</rt></ruby></h2>"),
            [.text(title: "第一章", body: "朝\n夜", rubyAnnotations: [ruby(0, 1, "あさ"), ruby(2, 1, "よる")])],
        )
    }

    func testValidationRejectsWhatCannotBeDrawn() {
        // "か" + combining dakuten, then a character outside the BMP.
        let body = "漢字か\u{3099}𠮷"
        let valid = [ruby(0, 2, "a"), ruby(2, 2, "b"), ruby(4, 2, "c")]
        XCTAssertEqual(EPUBRubyAnnotation.validated(valid.reversed(), in: body), valid, "sorted")
        let invalid = [
            ruby(-1, 1, "x"), ruby(0, 0, "x"), ruby(0, -1, "x"), ruby(0, 1, ""), ruby(5, 5, "x"), ruby(6, 1, "x"),
            ruby(2, 1, "splits the dakuten"), ruby(4, 1, "splits the surrogates"), ruby(1, .max, "x"), ruby(.max, 1, "x"),
        ]
        for annotation in invalid {
            XCTAssertEqual(EPUBRubyAnnotation.validated([annotation], in: body), [], "\(annotation)")
        }
        XCTAssertEqual(EPUBRubyAnnotation.validated([ruby(0, 2, "a"), ruby(1, 1, "overlap")], in: body), [ruby(0, 2, "a")])
        XCTAssertEqual(EPUBRubyAnnotation.validated([ruby(0, 1, "a")], in: ""), [])
    }

    func testStructureCacheKeepsAnnotationsAndDropsOlderRecords() throws {
        XCTAssertEqual(EPUBMetaRecord.currentVersion, 5)
        let url = try writeArchive([
            EPUBFixtures.container(),
            EPUBFixtures.opf(manifest: EPUBFixtures.item("p1", "p1.xhtml"), spine: "<itemref idref=\"p1\"/>"),
            EPUBFixtures.page("OEBPS/p1.xhtml", "<p>私は<ruby>猫<rt>ねこ</rt></ruby></p>"),
        ])
        let expected = EPUBPageContent.text(title: nil, body: "私は猫", rubyAnnotations: [ruby(2, 1, "ねこ")])
        XCTAssertEqual(try EPUBParser.open(url: url).pages.map(\.content), [expected])

        let fingerprint = try XCTUnwrap(EPUBFileFingerprint(url: url))
        var record = try XCTUnwrap(EPUBMetaStore.load(fingerprint: fingerprint))
        XCTAssertEqual(record.pages[0].rubyAnnotations, [ruby(2, 1, "ねこ")])
        XCTAssertEqual(try EPUBParser.open(url: url).pages.map(\.content), [expected], "restored")

        // A damaged record cannot put a reading outside the text.
        record.pages[0].rubyAnnotations = [ruby(2, 9, "x")]
        EPUBMetaStore.save(record, fingerprint: fingerprint)
        XCTAssertEqual(try EPUBParser.open(url: url).pages.map(\.content), [.text(title: nil, body: "私は猫")])

        record.version = 4
        EPUBMetaStore.save(record, fingerprint: fingerprint)
        XCTAssertNil(EPUBMetaStore.load(fingerprint: fingerprint))
        XCTAssertEqual(try EPUBParser.open(url: url).pages.map(\.content), [expected], "parsed again")
    }
}
