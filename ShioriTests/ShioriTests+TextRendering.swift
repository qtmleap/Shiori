import CoreText
@testable import Shiori
import ShioriCore
import UIKit
import WebKit
import XCTest

extension ShioriTests {
    private var lightPalette: TextChapterPalette {
        TextChapterPalette(darkBackground: false, warmth: 0)
    }

    func testTextRendererEscapesBookTextAsPlainText() {
        let hostile = #"<script>alert("x")</script><img src=x onerror='y'>&amp;"#
        let html = TextChapterRenderer.html(
            title: "<b>章</b>",
            body: hostile,
            style: TextReadingStyle(vertical: false),
            palette: lightPalette,
        )
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertFalse(html.contains("<b>"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;"))
        XCTAssertTrue(html.contains("onerror=&#39;y&#39;&gt;&amp;amp;"))
        XCTAssertTrue(html.contains("<h1>&lt;b&gt;章&lt;/b&gt;</h1>"))
        XCTAssertEqual(TextChapterRenderer.escape("a\0b"), "a\u{FFFD}b")
    }

    func testTextRendererBlocksScriptsAndExternalLoads() {
        let html = TextChapterRenderer.html(title: nil, body: "本文", style: .init(), palette: lightPalette)
        XCTAssertTrue(html.contains(#"content="default-src 'none'; style-src 'unsafe-inline'""#))
        XCTAssertFalse(html.lowercased().contains("<script"))
        XCTAssertFalse(html.contains("http://"))
        XCTAssertFalse(html.contains("https://"))

        XCTAssertTrue(TextChapterView.allowsNavigation(type: .other, isMainFrame: true, url: URL(string: "about:blank")))
        XCTAssertTrue(TextChapterView.allowsNavigation(type: .other, isMainFrame: true, url: nil))
        XCTAssertFalse(TextChapterView.allowsNavigation(type: .linkActivated, isMainFrame: true, url: nil))
        XCTAssertFalse(TextChapterView.allowsNavigation(
            type: .other,
            isMainFrame: true,
            url: URL(string: "https://example.com"),
        ))
        XCTAssertFalse(TextChapterView.allowsNavigation(
            type: .other,
            isMainFrame: false,
            url: URL(string: "about:blank"),
        ))
    }

    func testTextRendererWritingModeFontAndSize() {
        let vertical = TextChapterRenderer.html(
            title: nil,
            body: "本文",
            style: TextReadingStyle(vertical: true, font: .mincho, size: 22),
            palette: lightPalette,
        )
        XCTAssertTrue(vertical.contains(#"<html lang="ja" class="vertical">"#))
        XCTAssertTrue(vertical.contains("writing-mode:vertical-rl"))
        XCTAssertTrue(vertical.contains("line-break:strict"))
        XCTAssertTrue(vertical.contains("font-size:22px"))
        XCTAssertTrue(vertical.contains("Hiragino Mincho ProN"))

        let horizontal = TextChapterRenderer.html(
            title: nil,
            body: "本文",
            style: TextReadingStyle(vertical: false, font: .rounded, size: 99),
            palette: lightPalette,
        )
        XCTAssertTrue(horizontal.contains(#"class="horizontal""#))
        XCTAssertTrue(horizontal.contains("font-size:36px"), "Size must be clamped to 12...36")
        XCTAssertTrue(horizontal.contains("Hiragino Maru Gothic ProN"))
        XCTAssertTrue(TextChapterFonts.cssFamily(for: .gothic).hasSuffix("sans-serif"))
        XCTAssertTrue(TextChapterFonts.cssFamily(for: .mincho).hasSuffix("serif"))
    }

    func testTextRendererParagraphsAndTateChuYoko() {
        XCTAssertEqual(
            TextChapterRenderer.paragraphs("一行目\n\n「二行目」", vertical: true),
            "<p>一行目</p>\n<p class=\"blank\"><br></p>\n<p>「二行目」</p>\n",
        )
        XCTAssertEqual(
            TextChapterRenderer.inlineMarkup("第12話!? 2024年", vertical: true),
            "第<span class=\"tcy\">12</span>話<span class=\"tcy\">!?</span> 2024年",
        )
        XCTAssertEqual(TextChapterRenderer.inlineMarkup("第12話", vertical: false), "第12話")
        XCTAssertEqual(TextChapterRenderer.inlineMarkup("it's", vertical: true), "it&#39;s")
    }

    func testTextPaletteMatchesTheme() {
        XCTAssertEqual(TextChapterPalette(darkBackground: true, warmth: 0).backgroundHex, "#141417")
        XCTAssertEqual(TextChapterPalette(darkBackground: false, warmth: 0.5).backgroundHex, "#F5EBD6")
        XCTAssertEqual(lightPalette.foregroundHex, "#241F1A")
    }

    func testTextFontsAlwaysResolve() {
        for font in TextReadingStyle.Font.allCases {
            let face = TextChapterFonts.uiFont(for: font, size: 20)
            XCTAssertEqual(face.pointSize, 20, accuracy: 0.01)
            let characters = Array("あ漢。".utf16)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            let covered = CTFontGetGlyphsForCharacters(face as CTFont, characters, &glyphs, characters.count)
            XCTAssertTrue(covered, "\(font) must cover Japanese text")
        }
    }

    func testVerticalTextScrollGeometryStartsAtRightEdge() {
        let geometry = TextScrollGeometry(
            vertical: true,
            contentSize: CGSize(width: 1400, height: 800),
            viewportSize: CGSize(width: 400, height: 800),
        )
        XCTAssertEqual(geometry.maxOffset, 1000)
        XCTAssertEqual(geometry.offset(for: 0), CGPoint(x: 1000, y: 0))
        XCTAssertEqual(geometry.offset(for: 1), .zero)
        XCTAssertEqual(geometry.progress(at: CGPoint(x: 750, y: 0)), 0.25, accuracy: 0.0001)

        // Forward = leftwards one screenful (with 10% overlap); stops at the chapter edge.
        XCTAssertEqual(geometry.pagedOffset(from: CGPoint(x: 1000, y: 0), forward: true), CGPoint(x: 640, y: 0))
        XCTAssertEqual(geometry.pagedOffset(from: CGPoint(x: 200, y: 0), forward: true), .zero)
        XCTAssertNil(geometry.pagedOffset(from: .zero, forward: true))
        XCTAssertNil(geometry.pagedOffset(from: CGPoint(x: 1000, y: 0), forward: false))
        XCTAssertEqual(geometry.pagedOffset(from: .zero, forward: false), CGPoint(x: 360, y: 0))
    }

    func testTextScrollGeometryPreservesProportionAcrossResize() {
        let before = TextScrollGeometry(
            vertical: true,
            contentSize: CGSize(width: 3000, height: 800),
            viewportSize: CGSize(width: 400, height: 800),
        )
        let progress = before.progress(at: CGPoint(x: 1300, y: 0))
        let after = TextScrollGeometry(
            vertical: true,
            contentSize: CGSize(width: 2200, height: 400),
            viewportSize: CGSize(width: 800, height: 400),
        )
        XCTAssertEqual(after.progress(at: after.offset(for: progress)), progress, accuracy: 0.001)

        let horizontal = TextScrollGeometry(
            vertical: false,
            contentSize: CGSize(width: 400, height: 5000),
            viewportSize: CGSize(width: 400, height: 1000),
        )
        XCTAssertEqual(horizontal.offset(for: 0.5), CGPoint(x: 0, y: 2000))
        XCTAssertEqual(horizontal.pagedOffset(from: .zero, forward: true), CGPoint(x: 0, y: 900))
        XCTAssertNil(horizontal.pagedOffset(from: .zero, forward: false))

        let short = TextScrollGeometry(
            vertical: true,
            contentSize: CGSize(width: 300, height: 800),
            viewportSize: CGSize(width: 400, height: 800),
        )
        XCTAssertEqual(short.progress(at: .zero), 0)
        XCTAssertNil(short.pagedOffset(from: .zero, forward: true))
    }

    @MainActor
    func testTextProgressStoreClampsAndSurvives() {
        let store = TextProgressStore()
        XCTAssertNil(store.progress(forPage: 3))
        store.setProgress(1.7, forPage: 3)
        XCTAssertEqual(store.progress(forPage: 3), 1)
        store.setProgress(-1, forPage: 4)
        XCTAssertEqual(store.progress(forPage: 4), 0)
    }

    @MainActor
    func testTextChapterViewUsesScriptFreeEphemeralWebView() {
        let view = TextChapterView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let configuration = view.webView.configuration
        XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(view.webView.scrollView.maximumZoomScale, 1)
        XCTAssertTrue(view.geometry.vertical, "Japanese vertical writing is the default")
    }
}
