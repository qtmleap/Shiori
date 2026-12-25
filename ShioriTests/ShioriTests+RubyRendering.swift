@testable import Shiori
import ShioriCore
import UIKit
import XCTest

/// Ruby through the paginator and the CoreText page view.
@MainActor
final class RubyRenderingTests: XCTestCase {
    private let phone = CGSize(width: 390, height: 844)
    private let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)

    /// CoreText resets the context's fill colour to black after drawing a ruby reading.
    func testRubyPageKeepsThemeColourForTheTextAfterTheReading() throws {
        let body = "東京国国国\n" + Array(repeating: "国国国国国国", count: 4).joined(separator: "\n")
        for vertical in [true, false] {
            let style = TextReadingStyle(vertical: vertical, size: 32)
            let layout = TextPaginator.paginate(
                title: nil, body: body, style: style,
                metrics: TextPageMetrics.make(viewportSize: phone, safeAreaInsets: insets, style: style),
                rubyAnnotations: [EPUBRubyAnnotation(location: 0, length: 2, reading: "とうきょう")],
            )
            XCTAssertEqual(layout.result.content.rubyAnnotations.count, 1)
            XCTAssertEqual(layout.pageCount, 1)
            let page = try render(layout, palette: TextChapterPalette(darkBackground: true, warmth: 0))

            // The third line / column onwards: everything there is drawn after the reading.
            let skipped = 2 * 32 * TextPageTypography.lineHeightMultiple
            var after = layout.textRect
            if vertical {
                after.size.width -= skipped
            } else {
                after.origin.y += skipped
                after.size.height -= skipped
            }
            let background = page.brightness(x: 1, y: 1)
            XCTAssertLessThan(background, 40, "Dark paper")
            let ink = page.brightnesses(in: after).filter { abs($0 - background) > 24 }
            XCTAssertGreaterThan(ink.count, 500, "vertical \(vertical): text after the ruby is visible")
            // Foreground is 0.90 grey.
            XCTAssertEqual(ink.max() ?? 0, 230, accuracy: 6, "vertical \(vertical)")
            let darkest = page.brightnesses(in: CGRect(origin: .zero, size: phone)).min() ?? 0
            XCTAssertGreaterThanOrEqual(darkest, background - 3, "vertical \(vertical): no black glyph anywhere")
        }
    }

    /// The tint that repairs ruby pages flattens colour emoji, so it must stay off the other pages.
    func testOnlyRubyPagesAreTintedSoEmojiKeepTheirColours() throws {
        let filler = String(repeating: "国国国国国国\n", count: 60)
        let body = "東京国国国\n" + filler + "🍎🍎🍎国国国"
        let dark = TextChapterPalette(darkBackground: true, warmth: 0)
        let ruby = EPUBRubyAnnotation(location: 0, length: 2, reading: "とうきょう")
        for vertical in [true, false] {
            let style = TextReadingStyle(vertical: vertical, size: 32)
            let layout = TextPaginator.paginate(
                title: nil, body: body, style: style,
                metrics: TextPageMetrics.make(viewportSize: phone, safeAreaInsets: insets, style: style),
                rubyAnnotations: [ruby],
            )
            let last = layout.pageCount - 1
            XCTAssertGreaterThan(last, 0)
            XCTAssertTrue(layout.pageText(forPageIndex: last).contains("🍎"))
            XCTAssertTrue(layout.hasRuby(onPageIndex: 0))
            XCTAssertFalse(layout.hasRuby(onPageIndex: last))

            let screen = CGRect(origin: .zero, size: phone)
            let tinted = try render(layout, page: 0, palette: dark)
            let tintedInk = tinted.brightnesses(in: screen).max() ?? 0
            XCTAssertEqual(tintedInk, 230, accuracy: 6, "vertical \(vertical): themed text on the ruby page")

            let plain = try render(layout, page: last, palette: dark)
            XCTAssertGreaterThan(plain.saturatedCount(in: screen), 200, "vertical \(vertical): emoji in colour")
        }
    }

    func testRubyOffsetsSurviveCarriageReturnsAndHeading() {
        let body = "一\r\n東京へ\r\n\r\n😀吾輩\r\n"
        let source = body as NSString
        let ruby = ["東京", "吾輩"].map {
            EPUBRubyAnnotation(location: source.range(of: $0).location, length: 2, reading: "よみ")
        }
        let content = TextChapterContent(title: "第一章", body: body, rubyAnnotations: ruby)
        XCTAssertEqual(bases(content), ["東京", "吾輩"])
        XCTAssertEqual(
            TextChapterRenderer.paragraphs(body, vertical: false, rubyAnnotations: ruby),
            "<p>一</p>\n<p><ruby>東京<rt>よみ</rt></ruby>へ</p>\n<p class=\"blank\"><br></p>\n"
                + "<p>😀<ruby>吾輩<rt>よみ</rt></ruby></p>\n",
        )
    }

    func testUnusableRubyAnnotationsAreRejected() {
        let text = "東京都😀\n大阪"
        func ruby(_ location: Int, _ length: Int, _ reading: String = "a") -> EPUBRubyAnnotation {
            EPUBRubyAnnotation(location: location, length: length, reading: reading)
        }
        func kept(_ list: EPUBRubyAnnotation...) -> Int {
            TextChapterContent(title: nil, body: text, rubyAnnotations: list).rubyAnnotations.count
        }
        XCTAssertEqual(kept(ruby(0, 2), ruby(1, 2)), 1, "overlap")
        XCTAssertEqual(kept(ruby(3, 1)), 0, "split surrogate")
        XCTAssertEqual(kept(ruby(4, 1)), 0, "split surrogate tail")
        XCTAssertEqual(kept(ruby(3, 2)), 1, "whole emoji")
        XCTAssertEqual(kept(ruby(3, 4)), 0, "multi-line")
        XCTAssertEqual(kept(ruby(0, 2, "")), 0, "empty reading")
        XCTAssertEqual(kept(ruby(0, 0), ruby(-1, 2), ruby(7, 9), ruby(1, .max)), 0, "bounds")
    }

    func testParsedRubyReachesThePageAttributedString() throws {
        let chapter = TextEPUBFixture.xhtml(
            title: "A", body: "<h1>第一章</h1><p>私は<ruby>東京<rt>とうきょう</rt></ruby>で生れた。</p>",
        )
        let url = try TextEPUBFixture.write(files: ["OEBPS/a.xhtml": Data(chapter.utf8)], spine: ["a.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try EPUBParser.open(url: url)
        let text = try XCTUnwrap(document.textChapter(in: SpreadSlot(id: 0, pageIndices: [0])))
        XCTAssertEqual(text.rubyAnnotations.map(\.reading), ["とうきょう"])

        let page = TextPageTypography.attributedString(
            title: text.title, body: text.body, style: TextReadingStyle(), rubyAnnotations: text.rubyAnnotations,
        )
        let base = (page.string as NSString).range(of: "東京")
        XCTAssertNotEqual(base.location, NSNotFound)
        XCTAssertNotNil(page.attribute(TextPageTypography.rubyKey, at: base.location, effectiveRange: nil))
    }

    private func bases(_ content: TextChapterContent) -> [String] {
        content.rubyAnnotations.map {
            (content.text as NSString).substring(with: NSRange(location: $0.location, length: $0.length))
        }
    }

    private func render(
        _ layout: TextChapterLayout, page: Int = 0, palette: TextChapterPalette,
    ) throws -> PagePixels {
        let view = PaginatedTextPageView(frame: CGRect(origin: .zero, size: layout.metrics.viewportSize))
        view.configure(layout: layout, pageIndex: page, palette: palette)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.draw(view.bounds)
        }
        return try PagePixels(XCTUnwrap(image.cgImage))
    }
}

/// RGBA pixels of a rendered page, one per point, top row first.
private struct PagePixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        try buffer.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        bytes = buffer
    }

    /// Mean of red, green and blue (0 ... 255).
    func brightness(x: Int, y: Int) -> Double {
        let offset = (y * width + x) * 4
        return (Double(bytes[offset]) + Double(bytes[offset + 1]) + Double(bytes[offset + 2])) / 3
    }

    /// Pixels far from grey; themed text on dark paper has none.
    func saturatedCount(in rect: CGRect) -> Int {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return (Int(area.minY) ..< Int(area.maxY)).reduce(0) { total, y in
            total + (Int(area.minX) ..< Int(area.maxX)).count { x in
                let channels = bytes[(y * width + x) * 4 ..< (y * width + x) * 4 + 3]
                return Int(channels.max() ?? 0) - Int(channels.min() ?? 0) > 80
            }
        }
    }

    func brightnesses(in rect: CGRect) -> [Double] {
        let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return (Int(area.minY) ..< Int(area.maxY)).flatMap { y in
            (Int(area.minX) ..< Int(area.maxX)).map { brightness(x: $0, y: y) }
        }
    }
}
