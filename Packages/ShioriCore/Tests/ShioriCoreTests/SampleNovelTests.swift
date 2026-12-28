@testable import ShioriCore
import XCTest
import ZIPFoundation

/// The bundled vertical novel shows what the manga samples cannot: vertical text, ruby and searchable prose.
final class SampleNovelTests: XCTestCase {
    private var url: URL!

    override func setUpWithError() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("novel-\(UUID().uuidString).epub")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: url)
    }

    private func makeNovel() throws -> SampleEPUBGenerator.SampleSpec {
        let spec = try XCTUnwrap(SampleEPUBGenerator.defaultSamples.first(where: \.isVerticalText))
        try SampleEPUBGenerator.generateEPUB(spec: spec, at: url)
        return spec
    }

    private func entry(_ path: String) throws -> String {
        let archive = try Archive(url: url, accessMode: .read)
        var data = Data()
        _ = try archive.extract(XCTUnwrap(archive[path], path)) { data.append($0) }
        return try XCTUnwrap(String(bytes: data, encoding: .utf8))
    }

    func testSamplesHoldMangaAndANovel() {
        let samples = SampleEPUBGenerator.defaultSamples
        XCTAssertEqual(samples.filter(\.isVerticalText).count, 1)
        XCTAssertGreaterThanOrEqual(samples.filter { !$0.isVerticalText }.count, 2)
        XCTAssertEqual(Set(samples.map(\.fileName)).count, samples.count)
    }

    func testNovelParsesAsReflowableRightToLeftText() throws {
        let spec = try makeNovel()
        let document = try EPUBParser.open(url: url)

        XCTAssertEqual(document.metadata.title, spec.title)
        XCTAssertEqual(document.metadata.author, spec.author)
        XCTAssertEqual(document.metadata.language, "ja")
        XCTAssertEqual(document.metadata.pageProgressionDirection, .rtl)
        XCTAssertFalse(document.metadata.isFixedLayout)
        XCTAssertEqual(document.pageCount, spec.pageCount)
        XCTAssertNotNil(document.coverImage())
        XCTAssertEqual(document.toc.map(\.title), ["表紙"] + spec.chapters.map(\.title))
        XCTAssertEqual(document.toc.map(\.pageIndex), Array(0 ..< spec.pageCount))
        XCTAssertEqual(try DownloadValidator.validateBookFile(at: url).pageCount, spec.pageCount)
    }

    func testEveryChapterHasRubyOverItsText() throws {
        let spec = try makeNovel()
        let pages = try EPUBParser.open(url: url).pages.dropFirst()
        XCTAssertEqual(pages.count, spec.chapters.count)
        var readings: [String: String] = [:]
        var chaptersWithMatch = 0
        for (page, chapter) in zip(pages, spec.chapters) {
            guard case let .text(title, body, rubies) = page.content else {
                XCTFail("\(chapter.title) is no text")
                continue
            }
            XCTAssertEqual(title, chapter.title)
            XCTAssertGreaterThanOrEqual(rubies.count, 5, chapter.title)
            XCTAssertFalse(body.contains { "｜《》<>".contains($0) }, "markup is left in \(chapter.title)")
            for ruby in rubies {
                let range = NSRange(location: ruby.location, length: ruby.length)
                readings[(body as NSString).substring(with: range)] = ruby.reading
            }
            if body.contains("栞") {
                chaptersWithMatch += 1
            }
        }
        XCTAssertEqual(readings["栞"], "しおり")
        XCTAssertEqual(readings["珈琲"], "コーヒー")
        XCTAssertGreaterThanOrEqual(chaptersWithMatch, 2, "worth searching for")
    }

    func testChaptersAreSetVertically() throws {
        let spec = try makeNovel()
        XCTAssertTrue(try entry("OEBPS/styles/vertical.css").contains("writing-mode: vertical-rl"))
        XCTAssertTrue(try entry("OEBPS/package.opf").contains("page-progression-direction=\"rtl\""))
        for index in spec.chapters.indices {
            let chapter = try entry("OEBPS/text/chapter_\(index + 1).xhtml")
            XCTAssertTrue(chapter.contains("href=\"../styles/vertical.css\""))
            XCTAssertTrue(chapter.contains("<ruby><rb>"))
            XCTAssertTrue(XMLParser(data: Data(chapter.utf8)).parse(), "well-formed")
        }
        XCTAssertTrue(try XMLParser(data: Data(entry("OEBPS/package.opf").utf8)).parse(), "well-formed")
    }

    func testRubyMarkup() {
        XCTAssertEqual(
            SampleEPUBGenerator.rubyMarkup("赤い｜栞《しおり》と｜本棚《ほんだな》"),
            "赤い<ruby><rb>栞</rb><rt>しおり</rt></ruby>と<ruby><rb>本棚</rb><rt>ほんだな</rt></ruby>",
        )
    }
}
