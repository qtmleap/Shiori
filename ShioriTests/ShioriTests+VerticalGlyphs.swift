import CoreText
@testable import Shiori
import ShioriCore
import UIKit
import XCTest

// MARK: - Pixel probe

/// Ink of one glyph, in pixels with a top-left origin, relative to the center of its character cell.
struct GlyphInk {
    let width: CGFloat
    let height: CGFloat
    /// Center of the ink box from the cell center; positive is rightwards / downwards.
    let offsetX: CGFloat
    let offsetY: CGFloat

    var summary: String {
        "ink \(Int(width))x\(Int(height))px, offset from cell center (\(Int(offsetX)), \(Int(offsetY)))px"
    }
}

/// RGBA8 copy of an image, so pixels can be read independently of the renderer's native format.
struct PixelBuffer {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        bytes = data
    }

    /// Bounding box of the pixels that differ visibly from `other`, or `nil` when there are none.
    func differenceBounds(from other: PixelBuffer) -> CGRect? {
        guard width == other.width, height == other.height else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0 ..< height {
            for x in 0 ..< width {
                let index = (y * width + x) * 4
                guard abs(Int(bytes[index]) - Int(other.bytes[index])) > 64 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

/// Renders real `PaginatedTextPageView` instances and measures what they paint.
@MainActor
enum PageProbe {
    static let scale: CGFloat = 2
    static let fontSize = 36
    /// One em in rendered pixels.
    static let em = CGFloat(fontSize) * scale
    /// Small to keep pixel scans fast; the text area must stay above the paginator's minimum of 4 em per side.
    nonisolated static let viewport = CGSize(width: 240, height: 240)

    static func image(body: String, style: TextReadingStyle, viewport: CGSize, dark: Bool) -> UIImage {
        image(layout: layout(body: body, style: style, viewport: viewport), pageIndex: 0, dark: dark)
    }

    static func layout(body: String, style: TextReadingStyle, viewport: CGSize = viewport) -> TextChapterLayout {
        let metrics = TextPageMetrics.make(viewportSize: viewport, safeAreaInsets: .zero, style: style)
        return TextPaginator.paginate(title: nil, body: body, style: style, metrics: metrics)
    }

    static func image(layout: TextChapterLayout, pageIndex: Int, dark: Bool) -> UIImage {
        let viewport = layout.metrics.viewportSize
        let view = PaginatedTextPageView(frame: CGRect(origin: .zero, size: viewport))
        let palette = TextChapterPalette(darkBackground: dark, warmth: 0)
        view.configure(layout: layout, pageIndex: pageIndex, palette: palette)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: viewport, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
    }

    /// Ink of `glyph` as the second character of a column (or line) after `国`.
    ///
    /// The page is diffed against the same page with an ideographic space in that cell, and the cell center comes
    /// from `■`, so no CoreText glyph or line geometry is involved. Nothing follows the glyph, so a proportional
    /// advance cannot move other text.
    static func ink(of glyph: Character, style: TextReadingStyle) -> GlyphInk? {
        ink(of: glyph) { image(body: $0, style: style, viewport: viewport, dark: false) }
    }

    /// Same measurement on pages painted by `render`.
    static func ink(of glyph: Character, render: (_ body: String) -> UIImage) -> GlyphInk? {
        func pixels(_ cell: Character) -> PixelBuffer? {
            render("国\(cell)").cgImage.flatMap(PixelBuffer.init)
        }
        guard let blank = pixels("\u{3000}"),
              let cell = pixels("■")?.differenceBounds(from: blank),
              let ink = pixels(glyph)?.differenceBounds(from: blank)
        else { return nil }
        return GlyphInk(
            width: ink.width,
            height: ink.height,
            offsetX: ink.midX - cell.midX,
            offsetY: ink.midY - cell.midY,
        )
    }
}

// MARK: - Tests

@MainActor
extension ShioriTests {
    /// Runs `check` on the painted ink of every glyph, font and writing mode.
    private func forEachVerticalGlyph(
        _ glyphs: String,
        check: (Character, _ vertical: Bool, GlyphInk, _ message: String) -> Void,
    ) {
        for font in TextReadingStyle.Font.allCases {
            let face = TextChapterFonts.uiFont(for: font, size: CGFloat(PageProbe.fontSize)).fontName
            for vertical in [false, true] {
                let style = TextReadingStyle(vertical: vertical, font: font, size: PageProbe.fontSize)
                for glyph in glyphs {
                    let mode = vertical ? "vertical" : "horizontal"
                    guard let ink = PageProbe.ink(of: glyph, style: style) else {
                        XCTFail("\(glyph) \(font) (\(face)) \(mode): nothing was painted")
                        continue
                    }
                    check(glyph, vertical, ink, "\(glyph) \(font) (\(face)) \(mode): \(ink.summary)")
                }
            }
        }
    }

    func testVerticalGlyphLongMarksFollowWritingDirection() {
        forEachVerticalGlyph("ー…") { _, vertical, ink, message in
            if vertical {
                XCTAssertGreaterThan(ink.height, ink.width * 2, message)
            } else {
                XCTAssertGreaterThan(ink.width, ink.height * 2, message)
            }
        }
    }

    func testVerticalGlyphBracketsUseVerticalForms() {
        let margin = PageProbe.em * 0.1
        forEachVerticalGlyph("「」『』") { glyph, vertical, ink, message in
            // Opening brackets hug the text after them, closing brackets the text before them.
            let towardsNext: CGFloat = "「『".contains(glyph) ? 1 : -1
            if vertical {
                XCTAssertGreaterThan(ink.width, ink.height * 1.3, message)
                XCTAssertGreaterThan(ink.offsetY * towardsNext, margin, message)
            } else {
                XCTAssertGreaterThan(ink.height, ink.width * 1.3, message)
                XCTAssertGreaterThan(ink.offsetX * towardsNext, margin, message)
            }
        }
    }

    func testVerticalGlyphCommaAndFullStopSitUpperRight() {
        let margin = PageProbe.em * 0.1
        forEachVerticalGlyph("、。") { _, vertical, ink, message in
            // Horizontal writing: lower left. Vertical writing: upper right.
            let direction: CGFloat = vertical ? 1 : -1
            XCTAssertGreaterThan(ink.offsetX * direction, margin, message)
            XCTAssertLessThan(ink.offsetY * direction, -margin, message)
        }
    }

    /// Painted shape and place in the cell, as Japanese vertical writing expects them.
    private func looksVertical(_ glyph: Character, _ ink: GlyphInk) -> Bool {
        let margin = PageProbe.em * 0.1
        switch glyph {
            case "ー", "…": return ink.height > ink.width * 2
            case "「", "『": return ink.width > ink.height * 1.3 && ink.offsetY > margin
            case "」", "』": return ink.width > ink.height * 1.3 && ink.offsetY < -margin
            case "、", "。": return ink.offsetX > margin && ink.offsetY < -margin
            // Small kana: right of center instead of below it.
            default: return ink.offsetX > PageProbe.em * 0.05 && ink.offsetY < PageProbe.em * 0.08
        }
    }

    /// Every glyph that depends on a vertical form, small kana included, gets it from CoreText alone.
    func testVerticalGlyphNativeFormsInEveryFont() throws {
        for font in TextReadingStyle.Font.allCases {
            let style = TextReadingStyle(vertical: true, font: font, size: PageProbe.fontSize)
            for glyph in "ー…「」『』、。っゃョ" {
                let ink = try XCTUnwrap(PageProbe.ink(of: glyph, style: style))
                XCTAssertTrue(looksVertical(glyph, ink), "\(glyph) \(font): \(ink.summary)")
            }
        }
    }

    /// The explicit vertical font request must not move a single line or page break.
    func testVerticalGlyphFontRequestKeepsLayout() {
        let sentence = "「インタビュアー……」と、彼は言った。第12話!? Swift 2024年、ちょっと。"
        let body = String(repeating: sentence, count: 60)
        for font in TextReadingStyle.Font.allCases {
            let style = TextReadingStyle(vertical: true, font: font)
            let requested = TextPageTypography.attributedString(title: "第一章", body: body, style: style)
            let plain = NSMutableAttributedString(attributedString: requested)
            requested.enumerateAttribute(.font, in: NSRange(location: 0, length: requested.length)) { value, range, _ in
                guard let face = value as? UIFont, let base = UIFont(name: face.fontName, size: face.pointSize) else {
                    return XCTFail("Missing font")
                }
                plain.addAttribute(.font, value: base, range: range)
            }
            XCTAssertEqual(geometry(of: requested), geometry(of: plain), "\(font)")
        }
    }

    /// Start, length and origin of every line of one page.
    private func geometry(of string: NSAttributedString) -> [String] {
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: 960, height: 676), transform: nil)
        let progression = [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(), path, progression)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        XCTAssertGreaterThan(lines.count, 10)
        return zip(lines, origins).map { line, origin in
            let range = CTLineGetStringRange(line)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            return "\(range.location)+\(range.length) \(origin) \(width)"
        }
    }

    /// Full iPad-ratio dark pages per font, kept in the result bundle for visual comparison with a device:
    /// short repeated columns, and a wrapped mid-chapter page laid out the way the reader does it.
    func testVerticalGlyphSamplePageAttachments() {
        let sentence = "「インタビュアー……」と、彼は言った。『コーヒー』第12話。"
        let viewport = CGSize(width: 1024, height: 768)
        let chapter = Array(repeating: "\u{3000}" + String(repeating: sentence, count: 3), count: 40)
        for font in TextReadingStyle.Font.allCases {
            let style = TextReadingStyle(vertical: true, font: font)
            let columns = Array(repeating: sentence, count: 40).joined(separator: "\n")
            attach(
                PageProbe.image(body: columns, style: style, viewport: viewport, dark: true),
                name: "vertical-sample-\(font.rawValue)",
            )
            let layout = TextPaginationCache().layout(
                pageIndex: 0,
                title: "第一章",
                body: chapter.joined(separator: "\n"),
                style: style,
                viewportSize: viewport,
                safeAreaInsets: .zero,
            )
            XCTAssertGreaterThan(layout.pageCount, 2)
            attach(
                PageProbe.image(layout: layout, pageIndex: layout.pageCount / 2, dark: true),
                name: "vertical-chapter-\(font.rawValue)",
            )
        }
    }

    func attach(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
