import CoreText
@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

@MainActor
final class TextSearchTests: XCTestCase {
    private let phone = CGSize(width: 390, height: 844)
    private let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)

    private func chapter(_ index: Int, title: String? = nil, _ body: String) -> TextBookSearch.Chapter {
        TextBookSearch.Chapter(index: index, title: title, content: TextChapterContent(title: title, body: body))
    }

    // MARK: Search

    func testFindsJapaneseMatchesInReadingOrderWithExactOffsets() {
        let body = "吾輩は猫である。名前はまだ無い。\n猫は笑う。"
        let search = TextBookSearch(chapters: [
            chapter(0, title: "第一章", body),
            chapter(1, title: "第二章", "犬の話。"),
            chapter(4, title: "第三章", "また猫が来た。"),
        ])
        let result = search.search("猫")
        XCTAssertEqual(result.matches.map(\.chapterIndex), [0, 0, 4])
        XCTAssertEqual(result.matches.map(\.chapterTitle), ["第一章", "第一章", "第三章"])
        XCTAssertFalse(result.isTruncated)
        XCTAssertEqual(Set(result.matches.map(\.id)).count, 3)

        // Offsets count the heading and its line break, like the paginator does.
        let text = "第一章\n" + body
        for match in result.matches.prefix(2) {
            let range = NSRange(location: match.matchOffset, length: 1)
            XCTAssertEqual((text as NSString).substring(with: range), "猫")
            XCTAssertEqual(match.chapterProgress, Double(match.matchOffset) / Double(text.utf16.count), accuracy: 1e-12)
        }
        XCTAssertEqual(result.matches[0].matchOffset, 7)

        let groups = result.chapterGroups
        XCTAssertEqual(groups.map(\.chapterIndex), [0, 4])
        XCTAssertEqual(groups.map(\.matches.count), [2, 1])
    }

    func testIgnoresCaseAndWidthButNotKanaMarks() {
        let search = TextBookSearch(chapters: [
            chapter(0, "Swift is fast. SWIFT is safe. ｓｗｉｆｔ too. かき がき"),
        ])
        XCTAssertEqual(search.search("swift").matches.map(\.matchedText), ["Swift", "SWIFT", "ｓｗｉｆｔ"])
        XCTAssertEqual(search.search("  Swift\n").matches.count, 3, "Surrounding spaces are not part of the query")
        XCTAssertEqual(search.search("IS SAFE").matches.count, 1)
        XCTAssertEqual(search.search("かき").matches.count, 1, "が is another letter than か")
    }

    func testEmptyAndUnknownQueriesFindNothing() {
        let search = TextBookSearch(chapters: [chapter(0, "本文"), chapter(1, "")])
        for query in ["", "   ", "\n", "　", "存在しない"] {
            XCTAssertEqual(search.search(query), TextSearchResult(), "\(query.debugDescription)")
        }
        XCTAssertEqual(TextBookSearch(chapters: []).search("本文"), TextSearchResult())
    }

    func testSnippetShowsTheContextOnOneLine() throws {
        let short = try XCTUnwrap(TextBookSearch(chapters: [chapter(0, "the cat\n\n sat")]).search("cat").matches.first)
        XCTAssertEqual(short.snippetPrefix, "the ")
        XCTAssertEqual(short.matchedText, "cat")
        XCTAssertEqual(short.snippetSuffix, " sat")

        let long = String(repeating: "前", count: 100) + "目印" + String(repeating: "後", count: 100)
        let cut = try XCTUnwrap(TextBookSearch(chapters: [chapter(0, long)]).search("目印").matches.first)
        XCTAssertEqual(cut.snippetPrefix, "…" + String(repeating: "前", count: TextBookSearch.contextBefore))
        XCTAssertEqual(cut.snippetSuffix, String(repeating: "後", count: TextBookSearch.contextAfter) + "…")
        XCTAssertEqual(cut.snippet, cut.snippetPrefix + "目印" + cut.snippetSuffix)

        // The context starts in the middle of a family emoji, which must stay whole.
        let emoji = "👨‍👩‍👧‍👦" + String(repeating: "あ", count: TextBookSearch.contextBefore - 3) + "目印"
        let whole = try XCTUnwrap(TextBookSearch(chapters: [chapter(0, emoji)]).search("目印").matches.first)
        XCTAssertTrue(whole.snippetPrefix.hasPrefix("👨‍👩‍👧‍👦"))
    }

    func testLimitTruncatesAcrossChapters() {
        let search = TextBookSearch(chapters: [chapter(0, "ののの"), chapter(1, "ののの")])
        XCTAssertEqual(search.search("の", limit: 4).matches.map(\.chapterIndex), [0, 0, 0, 1])
        XCTAssertTrue(search.search("の", limit: 4).isTruncated)
        XCTAssertFalse(search.search("の", limit: 6).isTruncated, "Exactly as many matches as allowed is complete")
    }

    func testChapterProgressOpensThePageHoldingTheMatch() {
        let filler = String(repeating: "吾輩は猫である。名前はまだ無い。\r\n", count: 200)
        let body = filler + "目印は一つ目。\r\n" + filler + "目印は二つ目。" + filler
        let search = TextBookSearch(chapters: [chapter(0, title: "長い章", body)])
        let matches = search.search("目印").matches
        XCTAssertEqual(matches.count, 2)
        for vertical in [true, false] {
            for lineSpacing in TextLineSpacingPreset.allCases {
                let style = TextReadingStyle(vertical: vertical)
                let layout = TextPaginator.paginate(
                    title: "長い章", body: body, style: style,
                    metrics: TextPageMetrics.make(
                        viewportSize: phone, safeAreaInsets: insets, style: style,
                        options: TextLayoutOptions(lineSpacing: lineSpacing),
                    ),
                )
                for match in matches {
                    let page = layout.pageIndex(forProgress: match.chapterProgress)
                    XCTAssertTrue(NSLocationInRange(match.matchOffset, layout.pageRanges[page]))
                }
            }
        }
    }

    func testSearchesTheTextPagesOfADocument() throws {
        let url = try TextEPUBFixture.write(files: [
            "OEBPS/ch1.xhtml": Data(TextEPUBFixture.xhtml(title: "Book", body: "<p>Hello world</p>").utf8),
            "OEBPS/ch2.xhtml": Data(TextEPUBFixture.xhtml(
                title: "Book", body: "<h1>終章</h1><p><ruby>世界<rt>せかい</rt></ruby>と world</p>",
            ).utf8),
        ], spine: ["ch1.xhtml", "ch2.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try EPUBParser.open(url: url)
        let search = TextBookSearch(document: document)
        XCTAssertEqual(search.chapters.map(\.index), [0, 1])
        let matches = search.search("WORLD").matches
        XCTAssertEqual(matches.map(\.chapterIndex), [0, 1])
        XCTAssertEqual(matches.map(\.chapterTitle), [document.chapterTitle(forPage: 0), "終章"])
        XCTAssertTrue(search.search("せかい").matches.isEmpty, "Readings are not part of the text")
    }

    // MARK: Spacing presets

    func testLineSpacingPresetSetsTheLinePitch() throws {
        let body = String(repeating: "吾輩は猫である。名前はまだ無い。", count: 60)
        for vertical in [true, false] {
            let style = TextReadingStyle(vertical: vertical, size: 20)
            var pageCounts: [Int] = []
            for preset in TextLineSpacingPreset.allCases {
                let metrics = TextPageMetrics.make(
                    viewportSize: phone, safeAreaInsets: insets, style: style,
                    options: TextLayoutOptions(lineSpacing: preset),
                )
                let layout = TextPaginator.paginate(title: nil, body: body, style: style, metrics: metrics)
                let frame = try XCTUnwrap(layout.frame(forPageIndex: 0))
                var origins = [CGPoint](repeating: .zero, count: 4)
                CTFrameGetLineOrigins(frame, CFRange(location: 0, length: origins.count), &origins)
                for (first, second) in zip(origins, origins.dropFirst()) {
                    let pitch = vertical ? first.x - second.x : first.y - second.y
                    XCTAssertEqual(pitch, 20 * preset.lineHeightMultiple, accuracy: 1)
                }
                XCTAssertEqual(layout.pageRanges.map(\.length).reduce(0, +), body.utf16.count)
                pageCounts.append(layout.pageCount)
            }
            XCTAssertEqual(pageCounts, pageCounts.sorted())
            XCTAssertLessThan(try XCTUnwrap(pageCounts.first), try XCTUnwrap(pageCounts.last))
        }
    }

    func testMarginPresetSetsTheTextAreaAndIgnoresTheStatusBar() {
        func metrics(
            _ margin: TextMarginPreset, vertical: Bool = true, size: CGSize? = nil, top: CGFloat = 0,
        ) -> TextPageMetrics {
            TextPageMetrics.make(
                viewportSize: size ?? phone, safeAreaInsets: UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0),
                style: TextReadingStyle(vertical: vertical), options: TextLayoutOptions(margin: margin),
            )
        }
        for vertical in [true, false] {
            let areas = TextMarginPreset.allCases.map { metrics($0, vertical: vertical).textRect }
            XCTAssertTrue(areas[0].contains(areas[1]))
            XCTAssertTrue(areas[1].contains(areas[2]))
            XCTAssertGreaterThan(areas[0].width, areas[1].width)
            XCTAssertGreaterThan(areas[1].width, areas[2].width)
        }
        for margin in TextMarginPreset.allCases {
            XCTAssertEqual(metrics(margin), metrics(margin, top: 24), "Showing the HUD must not reflow the text")
        }
        // On a wide screen the length of the line sets the margins.
        let tablet = CGSize(width: 1366, height: 1024)
        let widths = TextMarginPreset.allCases.map { metrics($0, vertical: false, size: tablet).textRect.width }
        XCTAssertEqual(widths, widths.sorted(by: >))
        XCTAssertEqual(Set(widths).count, 3)
    }

    func testPaginationKeyFollowsEveryPreset() {
        let style = TextReadingStyle()
        var keys: Set<TextPaginationKey> = []
        for lineSpacing in TextLineSpacingPreset.allCases {
            for margin in TextMarginPreset.allCases {
                let options = TextLayoutOptions(lineSpacing: lineSpacing, margin: margin)
                for _ in 0 ..< 2 {
                    keys.insert(TextPaginationKey(TextPaginationRequest(
                        pageIndex: 0, title: nil, body: "本文", style: style,
                        metrics: TextPageMetrics.make(
                            viewportSize: phone, safeAreaInsets: insets, style: style, options: options,
                        ),
                    )))
                }
            }
        }
        XCTAssertEqual(keys.count, 9)
        XCTAssertEqual(
            TextPageMetrics.make(viewportSize: phone, safeAreaInsets: insets, style: style),
            TextPageMetrics.make(viewportSize: phone, safeAreaInsets: insets, style: style, options: .init()),
        )
    }

    func testRenderedChapterUsesThePresetsAndAllowsSelection() {
        let html = TextChapterRenderer.html(
            title: nil, body: "本文", style: .init(), palette: TextChapterPalette(darkBackground: false, warmth: 0),
            options: TextLayoutOptions(lineSpacing: .relaxed, margin: .wide),
        )
        XCTAssertTrue(html.contains("line-height:2.2;"))
        XCTAssertTrue(html.contains("--margin:1.7;"))
        XCTAssertTrue(html.contains("user-select:text"))
        XCTAssertFalse(html.contains("user-select:none"))
        XCTAssertFalse(html.contains("touch-callout:none"))
    }

    func testUnknownStoredPresetFallsBackToStandard() throws {
        let suite = "TextSearchTests.presets"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("gigantic", forKey: TextLineSpacingPreset.storageKey)
        defaults.set(TextMarginPreset.wide.rawValue, forKey: TextMarginPreset.storageKey)
        let lineSpacing = AppStorage(
            wrappedValue: TextLineSpacingPreset.standard, TextLineSpacingPreset.storageKey, store: defaults,
        )
        let margin = AppStorage(
            wrappedValue: TextMarginPreset.standard, TextMarginPreset.storageKey, store: defaults,
        )
        XCTAssertEqual(lineSpacing.wrappedValue, .standard)
        XCTAssertEqual(margin.wrappedValue, .wide)
    }

    // MARK: Look up

    func testWordLocatorFindsWordsAndSkipsPunctuation() {
        let text = "東京でSwiftを学ぶ。"
        func word(_ index: Int) -> String? {
            TextWordLocator.wordRange(in: text, at: index).map { (text as NSString).substring(with: $0) }
        }
        XCTAssertEqual(word(0), "東京")
        XCTAssertEqual(word(1), "東京")
        XCTAssertEqual(word(5), "Swift")
        XCTAssertNil(word(text.utf16.count - 1), "。 is not a word")
        XCTAssertNil(word(-1))
        XCTAssertNil(word(text.utf16.count))

        // Far into a long paragraph the range still counts from the start of the text.
        let long = String(repeating: "あ、", count: 500) + "Swift"
        XCTAssertEqual(TextWordLocator.wordRange(in: long, at: 1002), NSRange(location: 1000, length: 5))
    }

    func testPageViewFindsTheTouchedWordInBothDirections() throws {
        for vertical in [true, false] {
            let style = TextReadingStyle(vertical: vertical, size: 20)
            let body = "東京。\nSwift"
            let metrics = TextPageMetrics.make(viewportSize: phone, safeAreaInsets: insets, style: style)
            let layout = TextPaginator.paginate(title: nil, body: body, style: style, metrics: metrics)
            let view = PaginatedTextPageView(frame: CGRect(origin: .zero, size: phone))
            view.configure(
                layout: layout, pageIndex: 0, palette: TextChapterPalette(darkBackground: false, warmth: 0),
            )
            let area = metrics.textRect
            let pitch = 20 * TextPageTypography.lineHeightMultiple
            func point(line: CGFloat, along: CGFloat) -> CGPoint {
                vertical
                    ? CGPoint(x: area.maxX - (line + 0.5) * pitch, y: area.minY + along)
                    : CGPoint(x: area.minX + along, y: area.minY + (line + 0.5) * pitch)
            }
            for along in [5.0, 30] {
                let first = try XCTUnwrap(view.word(at: point(line: 0, along: along)), "vertical: \(vertical)")
                XCTAssertEqual(first.text, "東京")
                XCTAssertTrue(area.insetBy(dx: -2, dy: -2).contains(first.rect))
                XCTAssertEqual(vertical ? first.rect.height : first.rect.width, 40, accuracy: 1)
            }
            XCTAssertEqual(view.word(at: point(line: 1, along: 5))?.text, "Swift")
            XCTAssertNil(view.word(at: point(line: 0, along: 45)), "。 has no definition")
            XCTAssertNil(view.word(at: point(line: 6, along: 5)), "Nothing is written there")
        }
    }
}
