@testable import Shiori
import ShioriCore
import UIKit
import XCTest

@MainActor
final class ReaderFixesTests: XCTestCase {
    // MARK: - Page label

    private func label(
        _ layoutMode: ReaderLayoutMode, scrubbingTo preview: Int? = nil, page: Int, slot: [Int]?, total: Int = 10,
    ) -> String {
        ReaderPageLabel.liveLabel(
            layoutMode: layoutMode,
            scrubPreviewPage: preview,
            currentPage: page,
            currentSlot: slot.map { SpreadSlot(id: 0, pageIndices: $0) },
            pageCount: total,
        )
    }

    /// The Webtoon feed moves the page but leaves the slot where the book was opened.
    func testWebtoonLabelIgnoresStaleSlot() {
        XCTAssertEqual(label(.webtoon, page: 0, slot: [0]), "1 / 10")
        XCTAssertEqual(label(.webtoon, page: 4, slot: [0]), "5 / 10")
        XCTAssertEqual(label(.webtoon, page: 9, slot: [1, 2]), "10 / 10")
        XCTAssertEqual(label(.webtoon, page: 4, slot: nil), "5 / 10")
    }

    func testPagedLabelKeepsSpreads() {
        XCTAssertEqual(label(.paged, page: 1, slot: [1, 2]), "2-3 / 10")
        XCTAssertEqual(label(.paged, page: 3, slot: [3]), "4 / 10")
        XCTAssertEqual(label(.paged, page: 3, slot: nil), "4 / 10", "Before the slots are built")
    }

    func testLabelFollowsScrubPreview() {
        XCTAssertEqual(label(.paged, scrubbingTo: 6, page: 1, slot: [1, 2]), "7 / 10")
        XCTAssertEqual(label(.webtoon, scrubbingTo: 6, page: 1, slot: [0]), "7 / 10")
    }

    func testLabelStaysInRange() {
        XCTAssertEqual(label(.webtoon, page: 0, slot: nil, total: 0), "1 / 1")
        XCTAssertEqual(label(.webtoon, page: 12, slot: nil), "10 / 10")
        XCTAssertEqual(label(.webtoon, scrubbingTo: -1, page: 5, slot: nil), "1 / 10")
    }

    // MARK: - Load status

    func testSlotLoadStatus() {
        typealias Page = ReaderSlotLoadStatus.Page
        let loaded = Page(hasImage: true)
        let loading = Page()
        let failed = Page(didFail: true)
        let text = Page(isText: true)
        let expectations: [([Page], ReaderSlotLoadStatus)] = [
            ([loading], .loading),
            ([failed], .failed),
            ([loaded], .loaded),
            ([loaded, failed], .failed),
            ([failed, loading], .loading),
            ([failed, failed], .failed),
            ([loaded, loading], .loading),
            ([loaded, loaded], .loaded),
            ([text], .loaded),
            ([], .loaded),
        ]
        for (pages, status) in expectations {
            XCTAssertEqual(ReaderSlotLoadStatus.resolve(pages: pages), status, "\(pages)")
        }
    }

    // MARK: - Decode failure and retry

    func testDecodeFailureStopsSpinnerAndRetryRecovers() async throws {
        let decoder = StubPageDecoder()
        let controller = try makeSlot(pages: [0], decoder: decoder)
        show(controller)
        XCTAssertTrue(controller.spinner.isAnimating)
        XCTAssertTrue(controller.loadErrorView.isHidden)
        XCTAssertTrue(controller.shouldReceiveReaderTouch(in: controller.retryButton), "Nothing to retry yet")

        try await waitUntil("load error") { !controller.loadErrorView.isHidden }
        XCTAssertFalse(controller.spinner.isAnimating)
        XCTAssertTrue(controller.pageStates[0].didFail)
        XCTAssertFalse(controller.scrollView.isAccessibilityElement, "VoiceOver reaches the error instead of the page")
        XCTAssertEqual(controller.retryButton.accessibilityIdentifier, "reader.page.retry")
        XCTAssertFalse(controller.shouldReceiveReaderTouch(in: controller.retryButton))
        XCTAssertTrue(controller.shouldReceiveReaderTouch(in: controller.scrollView), "Page turns still work")
        XCTAssertTrue(controller.shouldReceiveReaderTouch(in: nil))

        // The reader restarts loading whenever it warms its neighbours; that must not hammer a broken page.
        let requests = decoder.requests.count
        controller.startLoading(foreground: true)
        XCTAssertTrue(controller.loadTasks.isEmpty)
        XCTAssertEqual(decoder.requests.count, requests)

        decoder.images = [0: Self.pageImage()]
        try pressRetry(on: controller)
        XCTAssertTrue(controller.spinner.isAnimating)
        XCTAssertTrue(controller.loadErrorView.isHidden)
        try await waitUntil("recovered page") { controller.pageStates[0].image != nil }
        XCTAssertFalse(controller.spinner.isAnimating)
        XCTAssertTrue(controller.loadErrorView.isHidden)
        XCTAssertFalse(controller.pageStates[0].didFail)
        XCTAssertTrue(controller.scrollView.isAccessibilityElement)
    }

    func testRetryThatFailsAgainShowsTheErrorAgain() async throws {
        let controller = try makeSlot(pages: [0], decoder: StubPageDecoder())
        show(controller)
        try await waitUntil("load error") { !controller.loadErrorView.isHidden }
        try pressRetry(on: controller)
        XCTAssertTrue(controller.loadErrorView.isHidden)
        try await waitUntil("second load error") { !controller.loadErrorView.isHidden }
        XCTAssertFalse(controller.spinner.isAnimating)
    }

    func testSpreadRetriesOnlyItsFailedPage() async throws {
        let decoder = StubPageDecoder()
        decoder.images = [0: Self.pageImage()]
        let controller = try makeSlot(pages: [0, 1], decoder: decoder)
        show(controller)
        try await waitUntil("load error") { !controller.loadErrorView.isHidden }
        let states = Dictionary(uniqueKeysWithValues: controller.pageStates.map { ($0.pageIndex, $0) })
        XCTAssertNotNil(states[0]?.image)
        XCTAssertEqual(states[0]?.didFail, false)
        XCTAssertEqual(states[1]?.didFail, true)

        decoder.images[1] = Self.pageImage()
        decoder.requests = []
        try pressRetry(on: controller)
        try await waitUntil("recovered spread") { states[1]?.image != nil }
        XCTAssertEqual(decoder.requests.map(\.page), [1])
        XCTAssertTrue(controller.loadErrorView.isHidden)
        XCTAssertFalse(controller.spinner.isAnimating)
    }

    /// A neighbour's decode ends without an image when the prefetch plan it joined is replaced; turning to that page
    /// must load it instead of showing an error.
    func testBackgroundFailureIsRetriedWhenThePageAppears() async throws {
        let decoder = StubPageDecoder()
        let controller = try makeSlot(pages: [0], decoder: decoder)
        controller.loadViewIfNeeded()
        try await waitUntil("background decode") { !decoder.requests.isEmpty && controller.loadTasks.isEmpty }
        XCTAssertEqual(decoder.requests.map(\.isForeground), [false])
        XCTAssertFalse(controller.pageStates[0].didFail)
        XCTAssertTrue(controller.loadErrorView.isHidden)

        decoder.images = [0: Self.pageImage()]
        show(controller)
        try await waitUntil("visible page") { controller.pageStates[0].image != nil }
        XCTAssertEqual(decoder.requests.last?.isForeground, true)
        XCTAssertTrue(controller.loadErrorView.isHidden)
        XCTAssertFalse(controller.spinner.isAnimating)
    }

    // MARK: - Support

    private func makeSlot(pages: [Int], decoder: StubPageDecoder) throws -> ReaderSlotViewController {
        var files = ["OEBPS/images/plate.png": TextEPUBFixture.pngData()]
        let spine = (0 ..< 2).map { "p\($0).xhtml" }
        for name in spine {
            let body = #"<div><img src="images/plate.png" alt=""/></div>"#
            files["OEBPS/\(name)"] = Data(TextEPUBFixture.xhtml(title: name, body: body).utf8)
        }
        let url = try TextEPUBFixture.write(files: files, spine: spine)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = try ReaderSlotViewController(
            slotIndex: 0,
            slot: SpreadSlot(id: 0, pageIndices: pages),
            document: EPUBParser.open(url: url),
            configuration: ReaderSlotConfiguration(
                direction: .rtl, darkBackground: true, marginCropEnabled: false, colorAdjustment: ColorAdjustment(),
                tapZonesEnabled: true, interactionMode: .iBunkoS,
            ),
        )
        XCTAssertFalse(controller.isTextSlot)
        controller.loadPageImage = { page, _, isForeground in
            await decoder.decode(page: page, isForeground: isForeground)
        }
        return controller
    }

    private func show(_ controller: UIViewController) {
        let window = makePerformanceWindow()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    /// Runs the button's own action, so an unwired button fails the test.
    private func pressRetry(on controller: ReaderSlotViewController) throws {
        let actions = controller.retryButton.actions(forTarget: controller, forControlEvent: .touchUpInside)
        let action = try XCTUnwrap(actions?.first, "The retry button does nothing")
        controller.perform(NSSelectorFromString(action))
    }

    private static func pageImage() -> UIImage {
        let size = CGSize(width: 20, height: 30)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
}

/// Stands in for the document's decoder; pages without an entry in `images` fail.
@MainActor
private final class StubPageDecoder {
    var images: [Int: UIImage] = [:]
    var requests: [(page: Int, isForeground: Bool)] = []

    func decode(page: Int, isForeground: Bool) async -> UIImage? {
        requests.append((page, isForeground))
        await Task.yield()
        return images[page]
    }
}
