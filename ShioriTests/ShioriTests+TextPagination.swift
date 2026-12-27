import CoreText
@testable import Shiori
import ShioriCore
import UIKit
import XCTest

extension ShioriTests {
    private var novel: String {
        let paragraph = "「吾輩は猫である。名前はまだ無い」と、第12話で言った!? どこで生れたかとんと見当がつかぬ。ABC 2024年😀"
        return Array(repeating: paragraph, count: 60).joined(separator: "\n\n")
    }

    private var phone: CGSize {
        CGSize(width: 390, height: 844)
    }

    private var insets: UIEdgeInsets {
        UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)
    }

    @MainActor
    private func paginate(
        _ body: String,
        title: String? = "第一章",
        style: TextReadingStyle = TextReadingStyle(),
        size: CGSize? = nil,
        cache: TextPaginationCache? = nil,
    ) -> TextChapterLayout {
        (cache ?? TextPaginationCache()).layout(
            pageIndex: 0,
            title: title,
            body: body,
            style: style,
            viewportSize: size ?? phone,
            safeAreaInsets: insets,
        )
    }

    private func assertGapless(_ layout: TextChapterLayout, file: StaticString = #filePath, line: UInt = #line) {
        var location = 0
        for range in layout.pageRanges {
            XCTAssertEqual(range.location, location, file: file, line: line)
            XCTAssertGreaterThan(range.length, 0, file: file, line: line)
            location = NSMaxRange(range)
        }
        XCTAssertEqual(location, layout.text.utf16.count, file: file, line: line)
        XCTAssertEqual(layout.pageCount, layout.pageRanges.count, file: file, line: line)
    }

    @MainActor
    func testTextPaginationRangesCoverChapterInBothDirections() {
        for font in TextReadingStyle.Font.allCases {
            for vertical in [true, false] {
                let layout = paginate(novel, style: TextReadingStyle(vertical: vertical, font: font, size: 20))
                XCTAssertGreaterThan(layout.pageCount, 2)
                XCTAssertEqual(layout.text, "第一章\n" + novel)
                assertGapless(layout)
            }
        }
    }

    @MainActor
    func testTextPaginationLinePitchMatchesLineHeight() throws {
        for vertical in [true, false] {
            let style = TextReadingStyle(vertical: vertical, size: 20)
            // Mixed Japanese / Latin lines must not change the pitch.
            let layout = paginate(String(repeating: "吾輩は猫ABC Swift", count: 8) + novel, title: nil, style: style)
            let frame = try XCTUnwrap(layout.frame(forPageIndex: 0))
            var origins = [CGPoint](repeating: .zero, count: 6)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: origins.count), &origins)
            for (first, second) in zip(origins, origins.dropFirst()) {
                let pitch = vertical ? first.x - second.x : first.y - second.y
                XCTAssertEqual(pitch, 20 * TextPageTypography.lineHeightMultiple, accuracy: 1)
            }
        }
    }

    @MainActor
    func testTextPaginationEmptyAndDegenerateChaptersKeepOnePage() {
        for body in ["", "\n\n  \n"] {
            let layout = paginate(body, title: nil)
            XCTAssertEqual(layout.pageCount, 1)
            XCTAssertEqual(layout.pageRanges, [NSRange(location: 0, length: 0)])
            XCTAssertEqual(layout.progress(forPageIndex: 0), 0)
            XCTAssertEqual(layout.pageIndex(forProgress: 1), 0)
            XCTAssertNil(layout.frame(forPageIndex: 0))
        }
        XCTAssertEqual(paginate("", title: "扉").text, "扉")
        let unsized = paginate(novel, size: .zero)
        XCTAssertEqual(unsized.pageCount, 1)
        assertGapless(unsized)
    }

    @MainActor
    func testTextPaginationProgressRoundTripsAndAnchorsAcrossReflow() {
        let before = paginate(novel)
        for index in 0 ..< before.pageCount {
            XCTAssertEqual(before.pageIndex(forProgress: before.progress(forPageIndex: index)), index)
        }
        XCTAssertEqual(before.pageIndex(forProgress: -1), 0)
        XCTAssertEqual(before.pageIndex(forProgress: .nan), 0)
        XCTAssertEqual(before.pageIndex(forProgress: 1), before.pageCount - 1)

        let reflows = [
            paginate(novel, style: TextReadingStyle(size: 30)),
            paginate(novel, style: TextReadingStyle(vertical: false, font: .gothic)),
            paginate(novel, size: CGSize(width: 844, height: 390)),
        ]
        let anchor = before.pageCount / 2
        let character = before.pageRanges[anchor].location
        for after in reflows {
            let page = after.pageIndex(forProgress: before.progress(forPageIndex: anchor))
            XCTAssertTrue(NSLocationInRange(character, after.pageRanges[page]))
        }
    }

    func testTextPaginationMarginsIgnoreStatusBarToggle() {
        for vertical in [true, false] {
            let style = TextReadingStyle(vertical: vertical)
            let hidden = TextPageMetrics.make(viewportSize: phone, safeAreaInsets: .zero, style: style)
            let shown = TextPageMetrics.make(
                viewportSize: phone,
                safeAreaInsets: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0),
                style: style,
            )
            XCTAssertEqual(hidden, shown)
            XCTAssertTrue(CGRect(origin: .zero, size: phone).contains(hidden.textRect))
        }
        let wide = TextPageMetrics.make(
            viewportSize: CGSize(width: 1366, height: 1024),
            safeAreaInsets: .zero,
            style: TextReadingStyle(vertical: false, size: 18),
        )
        XCTAssertEqual(wide.textRect.width, 18 * TextPageMetrics.maxHorizontalMeasure)
        XCTAssertEqual(wide.textRect.midX, 683, accuracy: 1)
    }

    @MainActor
    func testTextPaginationCacheReusesAndEvictsLeastRecentlyUsed() {
        let cache = TextPaginationCache(capacity: 2)
        func layout(_ page: Int, body: String = "本文") -> TextChapterLayout {
            cache.layout(
                pageIndex: page,
                title: nil,
                body: body,
                style: TextReadingStyle(),
                viewportSize: phone,
                safeAreaInsets: insets,
            )
        }
        let first = layout(0)
        let second = layout(1)
        XCTAssertTrue(layout(0) === first)
        XCTAssertFalse(layout(0, body: "別の本文") === first)
        XCTAssertEqual(cache.count, 2)
        XCTAssertFalse(layout(1) === second, "Chapter 1 was least recently used")
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
    }

    func testTextPageStepperCrossesChapterBoundaries() {
        let counts = [1, 3, 1, 2]
        func step(_ slot: Int, _ subPage: Int, _ delta: Int) -> ReaderPageAddress? {
            ReaderPageStepper.step(
                from: ReaderPageAddress(slotIndex: slot, subPageIndex: subPage),
                by: delta,
                slotCount: counts.count,
                subPageCount: { counts[$0] },
            )
        }
        XCTAssertEqual(step(1, 0, 1), ReaderPageAddress(slotIndex: 1, subPageIndex: 1))
        XCTAssertEqual(step(1, 2, -1), ReaderPageAddress(slotIndex: 1, subPageIndex: 1))
        XCTAssertEqual(step(1, 2, 1), ReaderPageAddress(slotIndex: 2, subPageIndex: 0))
        XCTAssertEqual(step(0, 0, 1), ReaderPageAddress(slotIndex: 1, subPageIndex: 0))
        XCTAssertEqual(step(2, 0, -1), ReaderPageAddress(slotIndex: 1, subPageIndex: 2))
        XCTAssertEqual(step(1, 99, 1), ReaderPageAddress(slotIndex: 2, subPageIndex: 0))
        XCTAssertNil(step(0, 0, -1))
        XCTAssertNil(step(3, 1, 1))
        XCTAssertNil(step(4, 0, -1))
        XCTAssertNil(step(1, 0, 2))
    }

    func testTextPaginationVerticalOrientationAttributes() {
        let text = "あ。ー「」A12!?abc2024"
        let attributed = TextPageTypography.attributedString(title: nil, body: text, style: TextReadingStyle())
        func value(_ key: NSAttributedString.Key, at index: Int) -> Any? {
            attributed.attribute(key, at: index, effectiveRange: nil)
        }
        for index in 0 ..< 5 {
            XCTAssertNotNil(value(TextPageTypography.verticalFormsKey, at: index), "Japanese stays upright")
        }
        XCTAssertNil(value(TextPageTypography.verticalFormsKey, at: 5), "Latin lies sideways")
        XCTAssertNotNil(value(TextPageTypography.baselineOffsetKey, at: 5), "Latin is centered in the column")
        XCTAssertNil(value(TextPageTypography.baselineOffsetKey, at: 0))
        XCTAssertNil(value(TextPageTypography.tateChuYokoKey, at: 6), "12 follows a letter")
        XCTAssertNil(value(TextPageTypography.tateChuYokoKey, at: 13), "Long numbers lie sideways")

        let combined = TextPageTypography.attributedString(title: nil, body: "第12話!?", style: TextReadingStyle())
        func combinedLength(_ index: Int) -> Int? {
            combined.attribute(TextPageTypography.tateChuYokoKey, at: index, effectiveRange: nil) as? Int
        }
        XCTAssertEqual(combinedLength(1), 2)
        XCTAssertEqual(combinedLength(4), 2)
        XCTAssertEqual(combinedLength(5), 2)
        XCTAssertNil(combined.attribute(.kern, at: 4, effectiveRange: nil))
        XCTAssertNil(combined.attribute(.kern, at: 5, effectiveRange: nil))
    }

    @MainActor
    func testTextPageViewRendersUprightGlyphsInsideMargins() throws {
        let light = TextChapterPalette(darkBackground: false, warmth: 0)
        let dark = TextChapterPalette(darkBackground: true, warmth: 0)
        let vertical = paginate("ー", title: nil, style: TextReadingStyle(size: 36))
        let horizontal = paginate("ー", title: nil, style: TextReadingStyle(vertical: false, size: 36))

        let column = try XCTUnwrap(inkBounds(vertical, palette: light))
        XCTAssertGreaterThan(column.height, column.width * 3, "ー turns into a vertical stroke")
        XCTAssertGreaterThan(column.minX, phone.width / 2, "Vertical writing starts at the right")
        XCTAssertTrue(vertical.textRect.contains(column))

        let row = try XCTUnwrap(inkBounds(horizontal, palette: light))
        XCTAssertGreaterThan(row.width, row.height * 3)
        XCTAssertLessThan(row.maxY, phone.height / 2)
        XCTAssertLessThan(row.maxX, phone.width / 2)

        let kanji = try XCTUnwrap(inkBounds(paginate("一", title: nil), palette: light))
        XCTAssertGreaterThan(kanji.width, kanji.height * 3, "一 is not rotated")

        for font in TextReadingStyle.Font.allCases {
            let style = TextReadingStyle(font: font, size: 36)
            // Body face, then the heavier and larger title face.
            for (pair, inTitle) in ["!?", "!!", "12"].flatMap({ [($0, false), ($0, true)] }) {
                let layout = paginate(inTitle ? "" : pair, title: inTitle ? pair : nil, style: style)
                let ink = try XCTUnwrap(inkBounds(layout, palette: light))
                let em = inTitle ? 36 * TextPageTypography.titleScale : 36
                if pair == "12" {
                    XCTAssertLessThan(ink.height, em)
                    XCTAssertGreaterThan(ink.width, em * 0.4)
                } else {
                    // Core Text may stack punctuation or combine it, depending on the font.
                    XCTAssertLessThanOrEqual(ink.height, 2 * em)
                    XCTAssertGreaterThan(ink.height, em * 0.4)
                }
                XCTAssertTrue(layout.textRect.contains(ink))
            }
        }

        // Same frames, other colours.
        XCTAssertEqual(inkBounds(vertical, palette: dark), column)

        let full = paginate(novel)
        for index in 0 ..< 2 {
            let ink = try XCTUnwrap(inkBounds(full, page: index, palette: light))
            XCTAssertTrue(full.textRect.insetBy(dx: -2, dy: -2).contains(ink))
        }
    }

    /// Bounding box, in points, of the pixels that differ from the page background.
    @MainActor
    private func inkBounds(_ layout: TextChapterLayout, page: Int = 0, palette: TextChapterPalette) -> CGRect? {
        let view = PaginatedTextPageView(frame: CGRect(origin: .zero, size: layout.metrics.viewportSize))
        view.configure(layout: layout, pageIndex: page, palette: palette)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.draw(view.bounds)
        }
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue,
            )
            context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let background = Int(pixels[0])
        var bounds: CGRect?
        for y in 0 ..< height {
            for x in 0 ..< width where abs(Int(pixels[y * width + x]) - background) > 48 {
                let pixel = CGRect(x: x, y: y, width: 1, height: 1)
                bounds = bounds?.union(pixel) ?? pixel
            }
        }
        return bounds
    }
}
