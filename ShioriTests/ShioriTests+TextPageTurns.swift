@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// Paged text chapters driven through the real `UIPageViewController` data source and page-turn code.
@MainActor
extension ShioriTests {
    func testTextTapsTurnPagesInsideChapterBeforeCrossingSlots() async throws {
        let reader = try await PagedReaderHarness()
        let count = reader.pageCount(ofSlot: 1)
        XCTAssertGreaterThan(count, 2)

        reader.coordinator.step(by: 1)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 0))
        for subPage in 1 ..< count {
            reader.coordinator.step(by: 1)
            XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: subPage))
            XCTAssertEqual(reader.visiblePage, reader.page)
        }
        XCTAssertEqual(reader.slotChanges, [1], "Pages inside a chapter never look like slot changes")
        XCTAssertEqual(reader.textTurns, count - 1)

        reader.coordinator.step(by: 1)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 2, subPageIndex: 0))
        reader.coordinator.step(by: -1)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: count - 1), "Back = last page")
        XCTAssertEqual(reader.slotIndex, 1)
    }

    func testTextSwipeNeighboursFollowWritingDirection() async throws {
        for vertical in [true, false] {
            let reader = try await PagedReaderHarness(style: TextReadingStyle(vertical: vertical))
            reader.coordinator.step(by: 1)
            reader.coordinator.step(by: 1)
            let next = ReaderPageAddress(slotIndex: 1, subPageIndex: 2)
            let previous = ReaderPageAddress(slotIndex: 1, subPageIndex: 0)
            XCTAssertEqual(reader.neighbour(before: true), vertical ? next : previous)
            XCTAssertEqual(reader.neighbour(before: false), vertical ? previous : next)
        }
    }

    func testImageSlotNextToHorizontalTextNeverSharesControllersWithUIKit() async throws {
        // Right-to-left book, left-to-right text: chapter 1 can be a swipe neighbour on both sides.
        let reader = try await PagedReaderHarness(style: TextReadingStyle(vertical: false))
        let text = ReaderPageAddress(slotIndex: 1, subPageIndex: 0)
        XCTAssertEqual(reader.neighbour(before: true), text, "Images keep the book's direction")
        let first = reader.coordinator.viewController(for: text, neighbourOf: reader.page)
        let second = reader.coordinator.viewController(for: text, neighbourOf: reader.page)
        XCTAssertNotNil(first)
        XCTAssertFalse(first === second)
    }

    func testCompletedSwipeMovesCursorAndCancelledSwipeDoesNot() async throws {
        let reader = try await PagedReaderHarness()
        reader.coordinator.step(by: 1)
        reader.swipe(before: true, completed: false)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 0))
        reader.swipe(before: true, completed: true)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 1))
        XCTAssertEqual(reader.textTurns, 1)
        XCTAssertGreaterThan(reader.store.progress(forPage: 1) ?? 0, 0)
    }

    func testTapsDuringPageTurnAreQueuedAndPlayedOnce() async throws {
        let reader = try await PagedReaderHarness()
        reader.coordinator.step(by: 1)
        XCTAssertNotNil(reader.beginSwipe(before: true))
        reader.coordinator.step(by: 1)
        reader.coordinator.step(by: 1)
        XCTAssertEqual(reader.page.subPageIndex, 0, "Never two animated turns at once")
        reader.finishSwipe(completed: false)
        // Played on the next main-queue turn, outside UIKit's completion callback.
        await reader.nextMainQueueTurn()
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 2))
        XCTAssertEqual(reader.coordinator.queuedSteps, 0)
    }

    func testTextReflowKeepsReadingPositionAndDropsStalePages() async throws {
        let reader = try await PagedReaderHarness()
        for _ in 0 ..< 4 {
            reader.coordinator.step(by: 1)
        }
        let progress = try XCTUnwrap(reader.store.progress(forPage: 1))
        let visible = reader.coordinator.currentController()

        reader.coordinator.updateViewport(size: CGSize(width: 844, height: 390), insets: .zero)
        XCTAssertTrue(reader.coordinator.currentController() === visible, "Rotation re-targets the visible page")
        try await reader.coordinator.awaitDisplayedPagination()
        XCTAssertTrue(reader.coordinator.currentController() === visible, "In place, once the new pages are known")
        XCTAssertEqual(visible?.page, reader.page)
        for controller in reader.coordinator.cache.values where controller.isTextSlot {
            XCTAssertEqual(controller.textGeneration, reader.coordinator.textGeneration)
        }

        reader.coordinator.parent.textStyle = TextReadingStyle(vertical: false, font: .gothic, size: 30)
        reader.coordinator.reflowTextIfNeeded()
        try await reader.coordinator.awaitDisplayedPagination()
        let layout = try XCTUnwrap(reader.coordinator.textLayout(forSlot: 1))
        XCTAssertEqual(reader.page.subPageIndex, layout.pageIndex(forProgress: progress))

        reader.coordinator.parent.textStyle = TextReadingStyle()
        reader.coordinator.updateViewport(size: PagedReaderHarness.phone, insets: .zero)
        try await reader.coordinator.awaitDisplayedPagination()
        XCTAssertEqual(reader.page.subPageIndex, 3, "Reflows never creep away from the stored position")
        XCTAssertEqual(reader.store.progress(forPage: 1), progress)
    }

    func testReflowDuringSwipeKeepsDestinationPosition() async throws {
        let landscape = CGSize(width: 844, height: 390)
        let count = try await PagedReaderHarness().pageCount(ofSlot: 1)
        XCTAssertGreaterThan(count, 3)
        var movedAnchors = 0
        // The new page breaks can arrive before or after the finger lifts.
        for (destination, landsWhilePending) in (1 ..< count).flatMap({ [($0, false), ($0, true)] }) {
            let reader = try await PagedReaderHarness()
            for _ in 0 ..< destination {
                reader.coordinator.step(by: 1)
            }
            let phoneLayout = try XCTUnwrap(reader.coordinator.textLayout(forSlot: 1))
            let progress = phoneLayout.progress(forPageIndex: destination)

            let target = try XCTUnwrap(reader.beginSwipe(before: true))
            XCTAssertEqual(target.page, ReaderPageAddress(slotIndex: 1, subPageIndex: destination))
            reader.coordinator.updateViewport(size: landscape, insets: .zero)
            XCTAssertTrue(reader.coordinator.isPaginationPending(1))
            if !landsWhilePending {
                try await reader.coordinator.awaitDisplayedPagination()
            }
            reader.land(on: target)
            try await reader.coordinator.awaitDisplayedPagination()

            let layout = try XCTUnwrap(reader.coordinator.textLayout(forSlot: 1))
            XCTAssertEqual(reader.page.subPageIndex, layout.pageIndex(forProgress: progress))
            XCTAssertEqual(target.page, reader.page)
            XCTAssertEqual(target.textGeneration, reader.coordinator.textGeneration)
            XCTAssertEqual(reader.store.progress(forPage: 1), progress, "Not the start of the reflowed page")
            if layout.progress(forPageIndex: reader.page.subPageIndex) < progress {
                movedAnchors += 1
            }

            reader.coordinator.updateViewport(size: PagedReaderHarness.phone, insets: .zero)
            try await reader.coordinator.awaitDisplayedPagination()
            XCTAssertEqual(reader.page.subPageIndex, destination, "Rotating back shows the page turned to")
            XCTAssertEqual(reader.store.progress(forPage: 1), progress)
        }
        XCTAssertGreaterThan(movedAnchors, 0, "The two layouts must break pages at different characters")
    }

    func testSwipeCompletionAfterJumpIsIgnored() async throws {
        let reader = try await PagedReaderHarness()
        reader.coordinator.step(by: 1)
        let target = try XCTUnwrap(reader.beginSwipe(before: true))
        reader.slotIndex = 2
        reader.coordinator.jump(toSlot: 2)
        let slotChanges = reader.slotChanges

        // A newer page change is still running when the old swipe reports back.
        let token = reader.coordinator.beginTransition()
        reader.land(on: target)
        XCTAssertTrue(reader.coordinator.isTransitioning, "Only its own completion ends the newer transition")
        XCTAssertEqual(reader.coordinator.transitionToken, token)
        reader.assertUntouched(at: ReaderPageAddress(slotIndex: 2, subPageIndex: 0), by: target)
        XCTAssertEqual(reader.store.progress(forPage: 1), 0)
        XCTAssertEqual(reader.slotChanges, slotChanges)
        XCTAssertEqual(reader.textTurns, 0)

        // Once nothing runs any more, a late completion only puts the right page back on screen.
        reader.coordinator.transitionStart = nil
        reader.land(on: target)
        XCTAssertEqual(reader.visiblePage, target.page)
        await reader.nextMainQueueTurn()
        XCTAssertEqual(reader.visiblePage, reader.page)
        reader.assertUntouched(at: ReaderPageAddress(slotIndex: 2, subPageIndex: 0), by: target)
    }

    func testSwipeCompletionAfterSlotRebuildIsIgnored() async throws {
        let reader = try await PagedReaderHarness()
        reader.coordinator.step(by: 1)
        reader.coordinator.step(by: 1)
        let progress = try XCTUnwrap(reader.store.progress(forPage: 1))
        let expected = reader.page
        let target = try XCTUnwrap(reader.beginSwipe(before: true))
        reader.coordinator.invalidateCache()
        reader.coordinator.reload(atSlot: 1)

        reader.land(on: target)
        reader.assertUntouched(at: expected, by: target)
        XCTAssertEqual(reader.store.progress(forPage: 1), progress)
        await reader.nextMainQueueTurn()
        XCTAssertEqual(reader.visiblePage, expected)

        reader.swipe(before: true, completed: true)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 2), "The next swipe counts again")
    }

    func testJumpOpensChapterStartAndReloadRestoresPosition() async throws {
        let reader = try await PagedReaderHarness()
        reader.store.setProgress(0.5, forPage: 1)
        reader.coordinator.reload(atSlot: 1)
        XCTAssertGreaterThan(reader.page.subPageIndex, 0, "Returning from Webtoon or a rebuild keeps the position")

        reader.coordinator.jump(toSlot: 2)
        reader.coordinator.jump(toSlot: 1)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 0), "Contents open at the start")
        XCTAssertEqual(reader.store.progress(forPage: 1), 0)
    }
}

/// Book: image, long chapter, image. Not in a window, so every page turn completes synchronously.
/// Chapters paginate off the main thread; by default the harness is returned once the long one knows its pages.
@MainActor
final class PagedReaderHarness {
    static let phone = CGSize(width: 390, height: 844)

    let store = TextProgressStore()
    let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
    private(set) var coordinator: PageCurlContainer.Coordinator!
    var slotIndex = 0
    private(set) var slotChanges: [Int] = []
    private(set) var textTurns = 0

    var page: ReaderPageAddress {
        coordinator.displayedPage
    }

    var visiblePage: ReaderPageAddress? {
        (pager.viewControllers?.first as? ReaderSlotViewController)?.page
    }

    init(style: TextReadingStyle = TextReadingStyle(), paginates: Bool = true) async throws {
        let paragraphs = String(repeating: "<p>吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。</p>", count: 120)
        let chapter = """
        <h1>第一章</h1>\(paragraphs)
        """
        let plate = #"<div><img src="images/plate.png" alt=""/></div>"#
        let url = try TextEPUBFixture.write(files: [
            "OEBPS/a.xhtml": Data(TextEPUBFixture.xhtml(title: "A", body: plate).utf8),
            "OEBPS/b.xhtml": Data(TextEPUBFixture.xhtml(title: "B", body: chapter).utf8),
            "OEBPS/c.xhtml": Data(TextEPUBFixture.xhtml(title: "C", body: plate).utf8),
            "OEBPS/images/plate.png": TextEPUBFixture.pngData(),
        ], spine: ["a.xhtml", "b.xhtml", "c.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try EPUBParser.open(url: url)
        XCTAssertEqual(document.textPageIndices(), [1])

        let container = PageCurlContainer(
            document: document,
            slots: document.pages.indices.map { SpreadSlot(id: $0, pageIndices: [$0]) },
            slotsRevision: 0,
            currentSlotIndex: Binding(get: { [unowned self] in slotIndex }, set: { [unowned self] in slotIndex = $0 }),
            direction: .rtl,
            transitionStyle: .curl,
            darkBackground: false,
            marginCropEnabled: false,
            colorAdjustment: ColorAdjustment(),
            tapZonesEnabled: true,
            interactionMode: .iBunkoS,
            textStyle: style,
            textProgressStore: store,
            onTextPageTurned: { [unowned self] in textTurns += 1 },
            onTapAction: { _ in },
            onSlotChanged: { [unowned self] in slotChanges.append($0) },
        )
        coordinator = PageCurlContainer.Coordinator(parent: container)
        coordinator.pageViewController = pager
        coordinator.updateViewport(size: Self.phone, insets: .zero)
        coordinator.reload(atSlot: 0)
        guard paginates else { return }
        coordinator.requestPagination(forSlot: 1, priority: .userInitiated)
        try await coordinator.awaitPagination("the chapter") { coordinator.textLayout(forSlot: 1) != nil }
    }

    func pageCount(ofSlot index: Int) -> Int {
        coordinator.textLayout(forSlot: index)?.pageCount ?? 0
    }

    func neighbour(before: Bool) -> ReaderPageAddress? {
        (neighbourController(before: before) as? ReaderSlotViewController)?.page
    }

    private func neighbourController(before: Bool) -> UIViewController? {
        guard let current = pager.viewControllers?.first else { return nil }
        return before
            ? coordinator.pageViewController(pager, viewControllerBefore: current)
            : coordinator.pageViewController(pager, viewControllerAfter: current)
    }

    /// Replays the delegate calls UIKit makes for an interactive swipe.
    func swipe(before: Bool, completed: Bool) {
        guard let target = beginSwipe(before: before) else { return XCTFail("No page on that side") }
        if completed {
            land(on: target)
        } else {
            finishSwipe(completed: false)
        }
    }

    func beginSwipe(before: Bool) -> ReaderSlotViewController? {
        guard let target = neighbourController(before: before) as? ReaderSlotViewController else { return nil }
        coordinator.pageViewController(pager, willTransitionTo: [target])
        return target
    }

    /// UIKit put `target` on screen and reports the swipe as completed.
    func land(on target: ReaderSlotViewController) {
        pager.setViewControllers([target], direction: .forward, animated: false)
        finishSwipe(completed: true)
    }

    func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// The cursor is still at `expected` and the superseded swipe's page did not become its cached controller.
    func assertUntouched(at expected: ReaderPageAddress, by target: ReaderSlotViewController) {
        XCTAssertEqual(page, expected)
        XCTAssertEqual(slotIndex, expected.slotIndex)
        XCTAssertFalse(coordinator.cache[expected] === target)
    }

    func finishSwipe(completed: Bool) {
        coordinator.pageViewController(
            pager,
            didFinishAnimating: true,
            previousViewControllers: [],
            transitionCompleted: completed,
        )
    }
}
