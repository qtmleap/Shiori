@testable import Shiori
import ShioriCore
import UIKit
import XCTest

/// What the paged reader does while a chapter's page count is still unknown.
///
/// The tests run on the main actor, so a requested pagination cannot be applied before the first `await`: everything
/// ahead of it sees the pending state deterministically.
@MainActor
final class AsyncPaginationTests: XCTestCase {
    private func visible(_ reader: PagedReaderHarness) -> ReaderSlotViewController? {
        reader.pager.viewControllers?.first as? ReaderSlotViewController
    }

    func testStepsIntoAPendingChapterAreQueuedAndPlayedOnItsPages() async throws {
        let reader = try await PagedReaderHarness(paginates: false)
        let coordinator: PageCurlContainer.Coordinator = reader.coordinator
        coordinator.step(by: 1)
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 0))
        XCTAssertTrue(coordinator.isPaginationPending(1))
        XCTAssertNil(coordinator.currentTextPosition())
        let placeholder = try XCTUnwrap(visible(reader))
        XCTAssertNil(placeholder.textLayout)
        XCTAssertNil(coordinator.pageViewController(reader.pager, viewControllerBefore: placeholder))
        XCTAssertNil(coordinator.pageViewController(reader.pager, viewControllerAfter: placeholder))

        coordinator.step(by: 1)
        coordinator.step(by: 1)
        XCTAssertEqual(reader.page.subPageIndex, 0, "Never skips past a chapter of unknown length")
        XCTAssertEqual(coordinator.queuedSteps, 2)

        try await coordinator.awaitDisplayedPagination()
        XCTAssertEqual(reader.page, ReaderPageAddress(slotIndex: 1, subPageIndex: 2))
        XCTAssertEqual(coordinator.queuedSteps, 0)
        XCTAssertEqual(reader.visiblePage, reader.page)
        let layout = try XCTUnwrap(coordinator.textLayout(forSlot: 1))
        XCTAssertTrue(visible(reader)?.textLayout === layout)
        XCTAssertEqual(reader.store.progress(forPage: 1), layout.progress(forPageIndex: 2))
    }

    func testTurningBackIntoAPendingChapterLandsOnItsLastPage() async throws {
        let reader = try await PagedReaderHarness(paginates: false)
        reader.slotIndex = 2
        reader.coordinator.jump(toSlot: 2)
        reader.coordinator.step(by: -1)
        XCTAssertEqual(reader.page.slotIndex, 1)
        XCTAssertTrue(reader.coordinator.isPaginationPending(1))

        try await reader.coordinator.awaitDisplayedPagination()
        let layout = try XCTUnwrap(reader.coordinator.textLayout(forSlot: 1))
        XCTAssertGreaterThan(layout.pageCount, 2)
        XCTAssertEqual(reader.page.subPageIndex, layout.pageCount - 1)
        XCTAssertEqual(reader.visiblePage, reader.page)
        XCTAssertTrue(reader.store.isAtEnd(forPage: 1))
    }

    func testJumpRequestLandsOnItsProgressWhetherThePagesAreKnownOrNot() async throws {
        let reader = try await PagedReaderHarness(paginates: false)
        let coordinator: PageCurlContainer.Coordinator = reader.coordinator
        coordinator.jump(ReaderJumpRequest(pageIndex: 1, chapterProgress: 0.5))
        XCTAssertEqual(reader.slotIndex, 1)
        try await coordinator.awaitDisplayedPagination()
        let layout = try XCTUnwrap(coordinator.textLayout(forSlot: 1))
        XCTAssertEqual(reader.page.subPageIndex, layout.pageIndex(forProgress: 0.5))
        XCTAssertEqual(reader.store.progress(forPage: 1), 0.5)

        let request = ReaderJumpRequest(pageIndex: 1, chapterProgress: 0.25)
        coordinator.jump(request)
        XCTAssertEqual(reader.page.subPageIndex, layout.pageIndex(forProgress: 0.25), "Inside the chapter on screen")
        XCTAssertEqual(reader.visiblePage, reader.page)
        coordinator.step(by: 1)
        coordinator.jump(request)
        XCTAssertEqual(reader.page.subPageIndex, layout.pageIndex(forProgress: 0.25) + 1, "A request is served once")
    }

    func testReflowKeepsTheOldPageUntilTheLatestLayoutArrives() async throws {
        let reader = try await PagedReaderHarness()
        let coordinator: PageCurlContainer.Coordinator = reader.coordinator
        for _ in 0 ..< 4 {
            coordinator.step(by: 1)
        }
        let progress = try XCTUnwrap(reader.store.progress(forPage: 1))
        let controller = try XCTUnwrap(visible(reader))

        coordinator.parent.textStyle = TextReadingStyle(vertical: false, size: 26)
        coordinator.reflowTextIfNeeded()
        XCTAssertTrue(visible(reader) === controller)
        XCTAssertNotNil(controller.textLayout, "The old page stays on screen")
        XCTAssertNil(coordinator.currentTextPosition(), "Pending")
        coordinator.parent.textStyle = TextReadingStyle(vertical: false, size: 22)
        coordinator.reflowTextIfNeeded()

        try await coordinator.awaitDisplayedPagination()
        let layout = try XCTUnwrap(coordinator.textLayout(forSlot: 1))
        XCTAssertEqual(layout.result.style.size, 22, "The superseded pagination is discarded")
        XCTAssertTrue(visible(reader) === controller)
        XCTAssertTrue(controller.textLayout === layout)
        XCTAssertEqual(reader.page.subPageIndex, layout.pageIndex(forProgress: progress))
        XCTAssertEqual(reader.store.progress(forPage: 1), progress)
    }

    // MARK: Cache

    private func request(pageIndex: Int) -> TextPaginationRequest {
        let style = TextReadingStyle()
        return TextPaginationRequest(
            pageIndex: pageIndex, title: nil, body: String(repeating: "吾輩は猫である。\n", count: 2000), style: style,
            metrics: TextPageMetrics.make(
                viewportSize: CGSize(width: 390, height: 844), safeAreaInsets: .zero, style: style,
            ),
        )
    }

    func testCancellingOneWaiterKeepsTheSharedPagination() async {
        let cache = TextPaginationCache()
        let shared = request(pageIndex: 0)
        let first = Task { await cache.paginate(shared) }
        let second = Task { await cache.paginate(shared) }
        await Task.yield()
        first.cancel()
        let cancelled = await first.value
        let kept = await second.value
        XCTAssertNil(cancelled)
        XCTAssertNotNil(kept)
        XCTAssertEqual(cache.count, 1)

        let other = request(pageIndex: 1)
        let lone = Task { await cache.paginate(other) }
        await Task.yield()
        lone.cancel()
        let abandoned = await lone.value
        XCTAssertNil(abandoned)
        XCTAssertEqual(cache.count, 1, "Nothing is stored for a pagination nobody waits for")

        let retried = await cache.paginate(other)
        XCTAssertNotNil(retried, "A cancelled job does not poison its key")
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(cache.count, 0)
    }

    func testPaginationStopsOnceItsTaskIsCancelled() async {
        let input = request(pageIndex: 0)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try TextPaginator.computePagination(input)
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled pagination must not finish")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }
}
