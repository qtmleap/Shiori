import JellyfinSDKUI
@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

final class PureUILogicTests: XCTestCase {
    // MARK: - Theme contrast

    func testMapleSecondaryAndTertiaryTextMeetWCAGAA() {
        let palette = ShioriPalette(appearance: .maple)
        let backgrounds = [
            ("backgroundTop", palette.backgroundTop), ("backgroundBottom", palette.backgroundBottom),
            ("surface", palette.surface), ("tabBarBackground", palette.tabBarBackground),
        ]
        for (ink, color) in [("secondaryText", palette.secondaryText), ("tertiaryText", palette.tertiaryText)] {
            for (name, background) in backgrounds {
                XCTAssertGreaterThanOrEqual(wcagContrast(UIColor(color), UIColor(background)), 4.5, "\(ink) on \(name)")
            }
        }
    }

    func testSystemSecondaryTextAndMapleSelectedTabMeetWCAGAA() {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let ink = UIColor(ShioriPalette(appearance: .system).secondaryText).resolvedColor(with: light)
        let background = UIColor.systemGroupedBackground.resolvedColor(with: light)
        // The ink is translucent: what is read is its blend with the background.
        let front = rgba(ink)
        let back = rgba(background)
        let mixed = (0 ..< 3).map { front[$0] * front[3] + back[$0] * (1 - front[3]) }
        let blended = UIColor(red: mixed[0], green: mixed[1], blue: mixed[2], alpha: 1)
        XCTAssertGreaterThanOrEqual(wcagContrast(blended, background), 4.5)

        let maple = ShioriPalette(appearance: .maple)
        XCTAssertGreaterThanOrEqual(
            wcagContrast(UIColor(maple.tabSelectionTint), UIColor(maple.tabBarBackground)), 4.5,
        )
    }

    func testSignInScreensWearTheActiveShelf() {
        for appearance in ShelfAppearance.allCases {
            let palette = ShioriPalette(appearance: appearance)
            let theme = JellyfinLoginTheme(appearance: appearance)
            XCTAssertEqual(theme.screenBackground, .clear, "The shelf gradient shows through")
            XCTAssertEqual(theme.sheetBackground, palette.backgroundTop)
            XCTAssertEqual(theme.surface, palette.surface)
            XCTAssertEqual(theme.fieldBorder, palette.fieldBorder)
            XCTAssertEqual(theme.primaryText, palette.primaryText)
            XCTAssertEqual(theme.secondaryText, palette.secondaryText)
        }
        XCTAssertNil(ShioriPalette(appearance: .system).fieldBorder)
    }

    func testSignInTextAndFieldOutlinesAreVisibleOnWoodShelves() throws {
        for appearance in [ShelfAppearance.maple, .walnut] {
            let palette = ShioriPalette(appearance: appearance)
            let border = try UIColor(XCTUnwrap(palette.fieldBorder))
            for background in [palette.backgroundTop, palette.backgroundBottom, palette.surface].map({ UIColor($0) }) {
                XCTAssertGreaterThanOrEqual(wcagContrast(border, background), 3, "\(appearance)")
                for ink in [palette.primaryText, palette.secondaryText] {
                    XCTAssertGreaterThanOrEqual(wcagContrast(UIColor(ink), background), 4.5, "\(appearance)")
                }
            }
        }
    }

    private func rgba(_ color: UIColor) -> [CGFloat] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        return [red, green, blue, alpha]
    }

    // MARK: - Scrubber

    /// Replays a drag through the production rules, the way `ReaderView` applies them.
    private func drag(from currentPage: Int, through targets: [Int]) -> (previews: [Int], jumps: [Int]) {
        var preview = currentPage
        var previews: [Int] = []
        var jumps: [Int] = []
        for target in targets {
            switch ReaderScrubbing.change(to: target, isScrubbing: true, previewPage: preview) {
                case let .preview(page):
                    preview = page
                    previews.append(page)
                case let .jump(page):
                    jumps.append(page)
                case .ignore:
                    break
            }
        }
        if let target = ReaderScrubbing.commitTarget(previewPage: preview, currentPage: currentPage) {
            jumps.append(target)
        }
        return (previews, jumps)
    }

    func testDraggingOnlyPreviewsAndReleaseJumpsExactlyOnce() {
        let result = drag(from: 3, through: [4, 4, 9, 9, 20, 17])
        XCTAssertEqual(result.previews, [4, 9, 20, 17])
        XCTAssertEqual(result.jumps, [17])
    }

    func testReleaseOnTheCurrentPageDoesNotJump() {
        let result = drag(from: 3, through: [8, 3])
        XCTAssertEqual(result.previews, [8, 3])
        XCTAssertEqual(result.jumps, [])
    }

    func testAdjustmentOutsideADragJumpsImmediately() {
        XCTAssertEqual(ReaderScrubbing.change(to: 5, isScrubbing: false, previewPage: 5), .jump(5))
    }

    func testStripPositionMapsToPageInReadingDirection() {
        func page(_ x: CGFloat, _ direction: ReadingDirection, count: Int = 11) -> Int {
            ReaderScrubbing.pageIndex(atX: x, width: 100, pageCount: count, direction: direction)
        }
        XCTAssertEqual(page(0, .ltr), 0)
        XCTAssertEqual(page(100, .ltr), 10)
        XCTAssertEqual(page(0, .rtl), 10)
        XCTAssertEqual(page(100, .rtl), 0)
        XCTAssertEqual(page(34, .ltr), 3)
        XCTAssertEqual(page(-50, .ltr), 0)
        XCTAssertEqual(page(500, .ltr), 10)
        XCTAssertEqual(page(50, .ltr, count: 1), 0)
        XCTAssertEqual(page(50, .ltr, count: 0), 0)
    }

    func testBooksScrubberHandleStaysInsideTheStripAndTracksTheFinger() {
        let width: CGFloat = 330
        func center(_ page: Int, _ direction: ReadingDirection, count: Int = 201) -> CGFloat {
            BooksScrubberLayout.centerX(forPage: page, pageCount: count, stripWidth: width, direction: direction)
        }
        XCTAssertEqual(center(0, .ltr), 15)
        XCTAssertEqual(center(200, .ltr), 315)
        XCTAssertEqual(center(0, .rtl), 315)
        XCTAssertEqual(center(200, .rtl), 15)
        XCTAssertEqual(center(100, .rtl), 165)
        XCTAssertEqual(center(500, .ltr), 315)
        XCTAssertEqual(center(0, .ltr, count: 1), 15)

        for direction in [ReadingDirection.ltr, .rtl] {
            for page in [0, 1, 96, 150, 200] {
                let touched = BooksScrubberLayout.page(
                    atX: center(page, direction), pageCount: 201, stripWidth: width, direction: direction,
                )
                XCTAssertEqual(touched, page)
            }
        }
        XCTAssertEqual(BooksScrubberLayout.page(atX: 0, pageCount: 201, stripWidth: width, direction: .rtl), 200)
        XCTAssertEqual(BooksScrubberLayout.page(atX: width, pageCount: 201, stripWidth: width, direction: .rtl), 0)

        // Narrow and zero widths clamp the effective handle width so the center never overflows.
        XCTAssertEqual(BooksScrubberLayout.centerX(forPage: 100, pageCount: 201, stripWidth: 20, direction: .ltr), 10)
        XCTAssertEqual(BooksScrubberLayout.centerX(forPage: 0, pageCount: 201, stripWidth: 0, direction: .rtl), 0)
        XCTAssertEqual(BooksScrubberLayout.page(atX: 10, pageCount: 201, stripWidth: 20, direction: .ltr), 0)
    }

    func testBooksScrubberSampleCountKeepsPortraitCells() {
        func samples(_ width: CGFloat, _ pageCount: Int = 201) -> Int {
            BooksScrubberLayout.sampleCount(forStripWidth: width, pageCount: pageCount)
        }
        XCTAssertEqual(samples(354), 13)
        XCTAssertEqual(samples(524), 19)

        // Cells stay taller than wide, close to a portrait manga page.
        for width: CGFloat in [354, 524] {
            let count = CGFloat(samples(width))
            let cellWidth = (width - (count - 1) * BooksScrubberLayout.cellSpacing) / count
            XCTAssertEqual(cellWidth / BooksScrubberLayout.stripHeight, 0.70, accuracy: 0.05)
        }

        // Never more cells than pages, nor more than the decode cap.
        XCTAssertEqual(samples(354, 5), 5)
        XCTAssertEqual(samples(354, 1), 1)
        XCTAssertEqual(samples(354, 0), 1)
        XCTAssertEqual(samples(2000), BooksScrubberLayout.maxSampleCount)

        // Narrow, zero and negative widths still yield one cell.
        for width: CGFloat in [20, 0, -10] {
            XCTAssertEqual(samples(width), 1)
        }
    }

    // MARK: - History date buckets

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute,
        )))
    }

    func testHistoryBucketsFollowCalendarDaysNotElapsedHours() throws {
        // Just after midnight on New Year's Day: the previous day is in another year.
        let now = try date(2027, 1, 1, 0, 5)
        func bucket(_ value: Date) -> HistoryDateBucket {
            HistoryDateBucket.bucket(for: value, now: now, calendar: calendar)
        }
        XCTAssertEqual(try bucket(date(2027, 1, 1, 0, 0)), .today)
        XCTAssertEqual(try bucket(date(2026, 12, 31, 23, 59)), .yesterday)
        XCTAssertEqual(try bucket(date(2026, 12, 31, 0, 0)), .yesterday)
        XCTAssertEqual(try bucket(date(2026, 12, 30, 23, 59)), .earlier)
        XCTAssertEqual(try bucket(date(2027, 1, 2)), .earlier, "Future timestamps are not today")
    }

    func testHistorySectionsSkipEmptyBucketsAndKeepOrder() throws {
        let now = try date(2026, 12, 25, 18)
        func entry(_ id: String, _ readAt: Date) -> ReadingHistoryEntry {
            ReadingHistoryEntry(bookId: id, bookTitle: id, pageIndex: 0, totalPages: 10, readAt: readAt)
        }
        let entries = try [
            entry("a", date(2026, 12, 25, 17)),
            entry("b", date(2026, 12, 25, 9)),
            entry("c", date(2026, 12, 1)),
            entry("d", date(2026, 11, 1)),
        ]
        let sections = HistoryDateBucket.sections(entries, now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.bucket), [.today, .earlier])
        XCTAssertEqual(sections.map { $0.entries.map(\.bookId) }, [["a", "b"], ["c", "d"]])
        XCTAssertTrue(HistoryDateBucket.sections([], now: now, calendar: calendar).isEmpty)
    }

    // MARK: - Ribbon colour filter

    func testColorFilterStripNeedsTwoDistinctColors() throws {
        func mark(_ page: Int, _ color: BookmarkRibbonColor) -> ShioriBookmark {
            ShioriBookmark(bookId: "b", bookTitle: "B", pageIndex: page, totalPages: 10, ribbonColor: color)
        }
        let first = try XCTUnwrap(BookmarkRibbonColor.allCases.first)
        let last = try XCTUnwrap(BookmarkRibbonColor.allCases.last)
        XCTAssertNotEqual(first, last)

        func visible(_ marks: [ShioriBookmark]) -> Bool {
            BookmarkColorFilter.isStripVisible(usedColors: BookmarkColorFilter.usedColors(in: marks))
        }
        XCTAssertFalse(visible([]))
        XCTAssertFalse(visible([mark(1, first)]))
        XCTAssertFalse(visible([mark(1, first), mark(2, first), mark(3, first)]), "Count colours, not bookmarks")
        XCTAssertTrue(visible([mark(1, last), mark(2, first)]))
        XCTAssertEqual(
            BookmarkColorFilter.usedColors(in: [mark(1, last), mark(2, first), mark(3, last)]),
            [first, last],
            "Palette order, without duplicates",
        )
    }

    func testColorFilterSelectionIsClearedOnceItCanNoLongerBeUndone() {
        let colors = BookmarkRibbonColor.allCases
        XCTAssertGreaterThanOrEqual(colors.count, 3)
        let (first, second, third) = (colors[0], colors[1], colors[2])

        func resolved(_ selected: BookmarkRibbonColor?, _ available: [BookmarkRibbonColor]) -> BookmarkRibbonColor? {
            BookmarkColorFilter.resolvedColorFilter(selected: selected, available: available)
        }
        XCTAssertNil(resolved(first, []))
        XCTAssertNil(resolved(first, [first]), "The strip is hidden even though the colour is still in use")
        XCTAssertNil(resolved(first, [second]))
        XCTAssertNil(resolved(first, [second, third]), "The selected colour was removed")
        XCTAssertNil(resolved(nil, [first, second]))
        XCTAssertEqual(resolved(first, [first, second]), first)
        XCTAssertEqual(resolved(third, [first, second, third]), third)
    }

    // MARK: - Mark as unread

    @MainActor
    func testMarkAsUnreadClearsCompletionAndProgress() throws {
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(),
            downloadManager: DownloadManager(),
            inMemoryStore: true,
        )
        store.books = [MangaItem(id: "done", title: "Done")]
        store.updateReadingProgress(bookId: "done", currentPage: 9, totalPages: 10)
        let finished = try XCTUnwrap(store.book(id: "done"))
        XCTAssertTrue(finished.isCompleted)
        XCTAssertFalse(finished.isUnread)

        store.markAsUnread(bookId: "done")

        let reset = try XCTUnwrap(store.book(id: "done"))
        XCTAssertFalse(reset.isCompleted)
        XCTAssertEqual(reset.currentPage, 0)
        XCTAssertNil(reset.lastReadDate)
        XCTAssertTrue(reset.isUnread)
    }
}
