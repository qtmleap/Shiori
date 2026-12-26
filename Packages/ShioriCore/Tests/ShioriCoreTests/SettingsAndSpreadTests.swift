@testable import ShioriCore
import UIKit
import XCTest

/// UT-P2-1: one unreadable setting never resets the others.
@MainActor
final class SettingsDecodingTests: XCTestCase {
    private typealias JSON = [String: Any]

    /// Differs from the default in every field, so "preserved" and "reset" cannot be confused.
    private let custom = ReaderSettings(
        interactionMode: ReaderInteractionMode.allCases.first { $0 != ReaderSettings().interactionMode }!,
        readingDirection: .ltr,
        layoutMode: ReaderLayoutMode.allCases.first { $0 != ReaderSettings().layoutMode }!,
        transitionStyle: PageTransitionStyle.allCases.first { $0 != ReaderSettings().transitionStyle }!,
        spreadMode: SpreadMode.allCases.first { $0 != ReaderSettings().spreadMode }!,
        singleCoverPage: false,
        spreadShift: true,
        marginCropEnabled: true,
        loupeMagnification: 3.5,
        tapZonesEnabled: false,
        keepScreenAwake: false,
        showPageNumberOverlay: false,
        colorAdjustment: ColorAdjustment(
            preset: .nightInvert, brightness: 0.2, contrast: 1.5, warmth: 0.3, invertColors: true, grayscale: true,
        ),
        shelfAppearance: .walnut,
        shelfLayout: .list,
        stackSeriesOnShelf: false,
        backgroundBrightnessDark: false,
        downloadQuality: .high,
        textStyle: TextReadingStyle(vertical: false, font: .rounded, size: 30),
    )

    private func json(_ settings: ReaderSettings) throws -> JSON {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? JSON)
    }

    private func decode(_ json: JSON) throws -> ReaderSettings {
        try JSONDecoder().decode(ReaderSettings.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// No setting is stored as any of these.
    private let malformed: [Any] = ["value-from-a-future-version", ["unexpected"], NSNull()]

    func testUnreadableFieldFallsBackAloneForEveryField() throws {
        let stored = try json(custom)
        let defaults = try json(ReaderSettings())
        XCTAssertEqual(stored.count, 19)
        XCTAssertEqual(try decode(stored), custom)

        for key in stored.keys {
            XCTAssertNotEqual(stored[key] as? NSObject, defaults[key] as? NSObject, "\(key) must differ from its default")
            for value in malformed {
                var expected = stored
                expected[key] = defaults[key]
                var broken = stored
                broken[key] = value
                XCTAssertEqual(try json(decode(broken)) as NSDictionary, expected as NSDictionary, "\(key) = \(value)")
            }
            var missing = stored
            missing[key] = nil
            XCTAssertEqual(try json(decode(missing))[key] as? NSObject, defaults[key] as? NSObject, key)
        }
    }

    func testUnreadableNestedFieldFallsBackAlone() throws {
        let stored = try json(custom)
        let defaults = try json(ReaderSettings())
        for group in ["colorAdjustment", "textStyle"] {
            let nested = try XCTUnwrap(stored[group] as? JSON)
            for key in nested.keys {
                for value in malformed {
                    var (broken, expected) = (stored, stored)
                    broken[group] = nested.merging([key: value]) { $1 }
                    expected[group] = try nested.merging([key: XCTUnwrap((defaults[group] as? JSON)?[key])]) { $1 }
                    let decoded = try json(decode(broken))
                    XCTAssertEqual(decoded as NSDictionary, expected as NSDictionary, "\(group).\(key) = \(value)")
                }
            }
        }
    }

    func testEveryLegacyShelfThemeMigratesAndKeepsTheOtherSettings() throws {
        let table: [ShelfTheme: (appearance: ShelfAppearance, layout: ShelfLayout)] = [
            .walnutWood: (.walnut, .shelf),
            .mapleWood: (.maple, .shelf),
            .modernGrid: (.system, .grid),
            .compactList: (.system, .list),
        ]
        XCTAssertEqual(Set(table.keys), Set(ShelfTheme.allCases))
        for (theme, shelf) in table {
            var stored = try json(custom)
            stored["shelfAppearance"] = nil
            stored["shelfLayout"] = nil
            stored["shelfTheme"] = theme.rawValue

            var expected = custom
            (expected.shelfAppearance, expected.shelfLayout) = (shelf.appearance, shelf.layout)
            XCTAssertEqual(try decode(stored), expected, theme.rawValue)
        }
    }

    func testShelfKeysResolveIndependentlyOfTheLegacyTheme() throws {
        func shelf(_ json: JSON) throws -> [String] {
            let settings = try decode(json)
            return [settings.shelfAppearance.rawValue, settings.shelfLayout.rawValue]
        }
        let both = ["shelfAppearance": "walnut", "shelfLayout": "list", "shelfTheme": "modernGrid"]
        XCTAssertEqual(try shelf(both), ["walnut", "list"], "the current keys win")
        XCTAssertEqual(try shelf(both.merging(["shelfLayout": "carousel"]) { $1 }), ["walnut", "grid"])
        XCTAssertEqual(try shelf(both.merging(["shelfAppearance": "oak"]) { $1 }), ["system", "list"])
        XCTAssertEqual(try shelf(["shelfTheme": "steampunk"]), ["system", "shelf"])
        XCTAssertEqual(try shelf([:]), ["system", "shelf"])
        XCTAssertEqual(try shelf(["shelfAppearance": "maple"]), ["maple", "shelf"], "an explicit choice is kept")
    }

    func testStoreKeepsReadableSettingsAcrossRelaunches() throws {
        let suite = "settings-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var stored = try json(custom)
        stored["transitionStyle"] = "hologram"
        stored["settingFromTheFuture"] = 1
        try defaults.set(JSONSerialization.data(withJSONObject: stored), forKey: SettingsStore.settingsKey)

        var expected = custom
        expected.transitionStyle = ReaderSettings().transitionStyle
        for _ in 0 ..< 2 {
            let store = SettingsStore(defaults: defaults)
            XCTAssertEqual(store.settings, expected)
            XCTAssertEqual(store.shelfAppearance, .walnut)
            store.save()
        }
    }
}

/// UT-P2-2: every page is reachable, whatever the spread options.
final class SpreadLayoutTests: XCTestCase {
    /// Every subset of wide pages for every page count up to 8, with every combination of the options.
    func testEveryPageAppearsExactlyOnceInAscendingOrder() {
        for pageCount in 0 ... 8 {
            for mask in 0 ..< (1 << pageCount) {
                let solo = Set((0 ..< pageCount).filter { mask & (1 << $0) != 0 })
                // Half of the solo pages are text chapters.
                let text = solo.filter { $0.isMultiple(of: 2) }
                for options in 0 ..< 8 {
                    let (double, cover, shift) = (options & 1 != 0, options & 2 != 0, options & 4 != 0)
                    let slots = SpreadLayoutEngine.buildSlots(
                        pageCount: pageCount,
                        isDoublePage: double,
                        singleCoverPage: cover,
                        spreadShift: shift,
                        widePageIndices: solo.subtracting(text),
                        textPageIndices: text,
                    )
                    let label = "pages \(pageCount) solo \(solo.sorted()) double \(double) cover \(cover) shift \(shift)"
                    guard slots.flatMap(\.pageIndices) == Array(0 ..< pageCount) else {
                        return XCTFail("\(label): \(slots.map(\.pageIndices))")
                    }
                    XCTAssertEqual(slots.map(\.id), Array(slots.indices), label)
                    XCTAssertTrue(slots.allSatisfy { (1 ... (double ? 2 : 1)).contains($0.pageIndices.count) }, label)
                    XCTAssertTrue(slots.filter(\.isSpread).allSatisfy { solo.isDisjoint(with: $0.pageIndices) }, label)
                    if double, cover != shift, pageCount > 0 {
                        XCTAssertEqual(slots[0].pageIndices, [0], label)
                    }
                    for page in 0 ..< pageCount {
                        let index = SpreadLayoutEngine.slotIndex(containing: page, in: slots)
                        XCTAssertTrue(slots[index].pageIndices.contains(page), label)
                    }
                }
            }
        }
    }

    func testPairingForOddAndEvenPageCounts() {
        func pairs(_ count: Int, cover: Bool, shift: Bool = false, wide: Set<Int> = []) -> [[Int]] {
            SpreadLayoutEngine.buildSlots(
                pageCount: count, isDoublePage: true, singleCoverPage: cover, spreadShift: shift, widePageIndices: wide,
            ).map(\.pageIndices)
        }
        XCTAssertEqual(pairs(5, cover: true), [[0], [1, 2], [3, 4]])
        XCTAssertEqual(pairs(6, cover: true), [[0], [1, 2], [3, 4], [5]])
        XCTAssertEqual(pairs(5, cover: false), [[0, 1], [2, 3], [4]])
        XCTAssertEqual(pairs(6, cover: true, shift: true), [[0, 1], [2, 3], [4, 5]])
        XCTAssertEqual(pairs(6, cover: false, shift: true), [[0], [1, 2], [3, 4], [5]])
        XCTAssertEqual(pairs(7, cover: true, wide: [2]), [[0], [1], [2], [3, 4], [5, 6]])
    }
}

/// UT-P2-2: margin crop and the longest-side limit of decoded pages.
final class PageImageBoundaryTests: XCTestCase {
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    override func setUp() {
        ImageProcessor.shared.clearCache()
    }

    private func image(
        _ size: CGSize = CGSize(width: 400, height: 600),
        border: UIColor = .white,
        ink: UIColor = .black,
        content: CGRect? = nil,
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            border.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            guard let content else { return }
            ink.setFill()
            context.fill(content)
        }
    }

    // MARK: Margin crop

    func testMarginsAreCroppedWithoutTouchingTheContent() throws {
        let content = CGRect(x: 60, y: 90, width: 260, height: 400)
        for (border, ink) in [(UIColor.white, UIColor.black), (.black, .white)] {
            let page = image(border: border, ink: ink, content: content)
            let rect = ImageProcessor.shared.normalizedMarginCropRect(for: page)

            let pixels = CGRect(x: rect.minX * 400, y: rect.minY * 600, width: rect.width * 400, height: rect.height * 600)
            XCTAssertTrue(pixels.contains(content), "\(pixels) cuts into the content")
            // 2.4 % padding plus the sampling grid.
            XCTAssertTrue(content.insetBy(dx: -16, dy: -24).contains(pixels), "\(pixels) keeps too much margin")

            let cropped = try XCTUnwrap(ImageProcessor.shared.cropMargins(of: page).cgImage)
            XCTAssertEqual(CGFloat(cropped.width), pixels.width, accuracy: 2)
            XCTAssertEqual(CGFloat(cropped.height), pixels.height, accuracy: 2)
        }
    }

    func testPagesWithoutAUsefulCropStayWhole() {
        let pages = [
            "blank": image(),
            "full bleed": image(content: CGRect(x: 0, y: 0, width: 400, height: 600)),
            "content below 45 % of the page": image(content: CGRect(x: 150, y: 220, width: 100, height: 160)),
            "narrower than 16 px": image(CGSize(width: 15, height: 600), content: CGRect(x: 5, y: 100, width: 5, height: 400)),
            "lower than 16 px": image(CGSize(width: 400, height: 15), content: CGRect(x: 100, y: 5, width: 200, height: 5)),
        ]
        for (name, page) in pages {
            XCTAssertEqual(ImageProcessor.shared.normalizedMarginCropRect(for: page), full, name)
            XCTAssertTrue(ImageProcessor.shared.cropMargins(of: page) === page, name)
        }
    }

    /// Content in one corner: no side loses more than a third of the page.
    func testCropNeverRemovesMoreThanAThirdPerSide() {
        let rect = ImageProcessor.shared.normalizedMarginCropRect(
            for: image(content: CGRect(x: 260, y: 400, width: 130, height: 190)),
        )
        XCTAssertNotEqual(rect, full)
        XCTAssertLessThanOrEqual(rect.minX, 1.0 / 3 + 0.01)
        XCTAssertLessThanOrEqual(rect.minY, 1.0 / 3 + 0.01)
        XCTAssertGreaterThan(rect.minX, 0.25)
        XCTAssertGreaterThan(rect.minY, 0.25)
        XCTAssertLessThanOrEqual(rect.maxX, 1)
        XCTAssertLessThanOrEqual(rect.maxY, 1)
    }

    // MARK: Longest side

    func testDecodeCapsTheLongestSideAndNeverUpscales() throws {
        let landscape = try XCTUnwrap(image(CGSize(width: 300, height: 200)).pngData())
        let portrait = try XCTUnwrap(image(CGSize(width: 200, height: 300)).pngData())
        for (limit, longest) in [(299, 299), (300, 300), (301, 300), (4096, 300), (150, 150), (0, 1), (-5, 1)] {
            for data in [landscape, portrait] {
                let decoded = try XCTUnwrap(EPUBDocument.decodeImage(from: data, maxPixelDimension: CGFloat(limit)))
                let size = decoded.image.size
                XCTAssertEqual(max(size.width, size.height), CGFloat(longest), "limit \(limit)")
                XCTAssertEqual(decoded.sourceSize.map { max($0.width, $0.height) }, 300)
            }
        }
    }

    func testDefaultPageLimitIsClamped() {
        let previous = EPUBDocument.defaultPageMaxPixelDimension
        defer { EPUBDocument.defaultPageMaxPixelDimension = previous }
        for (requested, applied) in [(0, 1200), (1199, 1200), (1200, 1200), (4096, 4096), (4097, 4096)] {
            EPUBDocument.defaultPageMaxPixelDimension = CGFloat(requested)
            XCTAssertEqual(EPUBDocument.defaultPageMaxPixelDimension, CGFloat(applied))
        }
    }

    func testPageLoadsRespectTheDefaultAndTheZoomLimit() async throws {
        let document = try openArchive([EPUBFixtures.image("1.png", width: 5000)])
        let page = await document.loadPageImage(at: 0)
        XCTAssertEqual(page?.size.width, EPUBDocument.defaultPageMaxPixelDimension)
        let zoomed = await document.loadPageImage(at: 0, maxPixelDimension: 10000)
        XCTAssertEqual(zoomed?.size.width, 4096)
    }
}
