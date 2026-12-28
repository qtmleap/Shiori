import Observation
@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ReaderUIPolishTests: XCTestCase {
    // MARK: Loupe

    /// Every HUD preset puts the loupe somewhere else; none may offer it over the Webtoon feed.
    func testWebtoonHidesLoupeButtonAndClearsLoupeMode() async throws {
        let loupe = String(localized: "ルーペ")
        let exitLoupe = String(localized: "終了")
        for mode in ReaderInteractionMode.allCases {
            let journey = try ReaderJourney()
            defer { journey.tearDown() }
            let store = journey.library.settingsStore
            store.settings.interactionMode = mode
            _ = try await journey.open()
            try journey.tap(.toggleHUD)
            try await journey.press(loupe)
            try await waitUntil("\(mode) loupe mode") { journey.hasButton(exitLoupe) }

            store.settings.layoutMode = .webtoon
            try await waitUntil("\(mode) HUD without loupe") {
                !journey.hasButton(loupe) && !journey.hasButton(exitLoupe)
            }
            XCTAssertTrue(journey.hasButton(String(localized: "しおり")), "\(mode): the HUD itself stays up")

            // Hiding the button alone would bring the loupe banner back here.
            store.settings.layoutMode = .paged
            try await waitUntil("\(mode) paged HUD") { journey.hasButton(loupe) }
            XCTAssertFalse(journey.hasButton(exitLoupe), "\(mode): loupe mode survived Webtoon mode")
        }
    }

    func testTextSlotSnapshotShowsItsPage() async throws {
        let reader = try await FadeReader(startSlot: FadeReader.textSlot)
        defer { reader.tearDown() }
        let controller = try XCTUnwrap(reader.visible)
        XCTAssertTrue(controller.isTextSlot)
        let snapshot = try XCTUnwrap(controller.makeSnapshot())
        XCTAssertEqual(snapshot.size, controller.view.bounds.size, "Loupe touches map onto the whole slot")
        XCTAssertGreaterThan(try inkedPixels(in: snapshot), 500, "The text itself is in the snapshot")
    }

    /// Dark pixels on the light page.
    private func inkedPixels(in image: UIImage) throws -> Int {
        let source = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 255, count: source.width * source.height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: source.width, height: source.height, bitsPerComponent: 8,
                bytesPerRow: source.width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue,
            ))
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        }
        return pixels.count { $0 < 100 }
    }

    // MARK: Fade

    func testPageTurnAnimationFollowsStyleAndReduceMotion() async throws {
        let reader = try await FadeReader()
        defer { reader.tearDown() }
        let coordinator = reader.coordinator
        for reduceMotion in [false, true] {
            coordinator.isReduceMotionEnabled = { reduceMotion }
            for style in PageTransitionStyle.allCases {
                coordinator.parent = reader.container(style: style)
                XCTAssertEqual(coordinator.pageTurnAnimation(animated: false), .none)
                let expected: PageCurlContainer.Coordinator.PageTurnAnimation =
                    style == .fade ? (reduceMotion ? .none : .crossDissolve) : .native
                XCTAssertEqual(coordinator.pageTurnAnimation(animated: true), expected, "\(style) \(reduceMotion)")
            }
        }
    }

    func testFadeStepsDissolveInPlaceAndKeepSwipeNeighbours() async throws {
        let reader = try await FadeReader()
        defer { reader.tearDown() }
        for (delta, slot) in [(1, 1), (1, 2), (-1, 1)] {
            reader.coordinator.step(by: delta)
            XCTAssertTrue(reader.isDissolving)
            XCTAssertTrue(reader.coordinator.isTransitioning, "Taps queue up until the dissolve ends")
            XCTAssertEqual(reader.visible?.slotIndex, slot)
            XCTAssertEqual(try reader.visibleOffset(), 0, accuracy: 0.5, "The page fades in place instead of sliding")
            try await reader.settle(at: slot)
            try await waitUntil("neighbour reload") { !reader.coordinator.neighbourReloadPending }
            // Right to left: the next page waits on the left.
            XCTAssertEqual(try reader.swipeNeighbours(), [slot + 1, slot - 1])
        }
        XCTAssertEqual(reader.model.slot, 1)
    }

    func testFadeQueuesTapsDuringDissolve() async throws {
        let reader = try await FadeReader()
        defer { reader.tearDown() }
        for _ in 0 ..< 3 {
            reader.coordinator.step(by: 1)
        }
        XCTAssertEqual(reader.visible?.slotIndex, 1)
        try await reader.settle(at: 3)
    }

    /// Contents, slider and thumbnails move the binding, which reaches the container as a SwiftUI update.
    func testFadeDissolvesJumpsOfAnyDistance() async throws {
        let reader = try await FadeReader()
        defer { reader.tearDown() }
        for slot in [3, 0] {
            reader.model.slot = slot
            try await waitUntil("jump to \(slot)") { reader.visible?.slotIndex == slot }
            XCTAssertTrue(reader.isDissolving)
            try await reader.settle(at: slot)
        }
    }

    func testFadeWithReduceMotionChangesPagesWithoutAnimation() async throws {
        let reader = try await FadeReader()
        defer { reader.tearDown() }
        reader.coordinator.isReduceMotionEnabled = { true }
        reader.coordinator.step(by: 1)
        XCTAssertFalse(reader.isDissolving)
        XCTAssertFalse(reader.coordinator.isTransitioning)
        XCTAssertEqual(reader.visible?.slotIndex, 1)

        reader.model.slot = 3
        try await waitUntil("jump") { reader.visible?.slotIndex == 3 }
        XCTAssertFalse(reader.isDissolving)
        try await reader.settle(at: 3)
    }
}

/// `PageCurlContainer` in its `.fade` style, hosted by SwiftUI in a real window: four images, then a text chapter.
@MainActor
private final class FadeReader {
    @Observable
    final class Model {
        var slot: Int
        init(slot: Int) {
            self.slot = slot
        }
    }

    private struct Host: View {
        @Bindable var model: Model
        let container: (Binding<Int>) -> PageCurlContainer

        var body: some View {
            container($model.slot).ignoresSafeArea()
        }
    }

    static let textSlot = 4

    let model: Model
    let coordinator: PageCurlContainer.Coordinator
    private let pages: UIPageViewController
    private let window = makePerformanceWindow()
    private let pixelLimit = EPUBDocument.defaultPageMaxPixelDimension

    init(startSlot: Int = 0) async throws {
        let plate = #"<div><img src="images/plate.png" alt=""/></div>"#
        let text = "<p>" + String(repeating: "吾輩は猫である。名前はまだ無い。", count: 40) + "</p>"
        var files = ["OEBPS/images/plate.png": TextEPUBFixture.pngData()]
        let spine = (0 ... Self.textSlot).map { "p\($0).xhtml" }
        for (index, name) in spine.enumerated() {
            let body = index == Self.textSlot ? text : plate
            files["OEBPS/\(name)"] = Data(TextEPUBFixture.xhtml(title: name, body: body).utf8)
        }
        let url = try TextEPUBFixture.write(files: files, spine: spine)
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try EPUBParser.open(url: url)
        XCTAssertEqual(document.textPageIndices(), [Self.textSlot])

        let model = Model(slot: startSlot)
        let host = UIHostingController(rootView: Host(model: model) { slot in
            Self.container(document: document, slot: slot, style: .fade)
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        try await waitUntil("page container") { host.children.contains { $0 is UIPageViewController } }
        pages = try XCTUnwrap(host.children.compactMap { $0 as? UIPageViewController }.first)
        coordinator = try XCTUnwrap(pages.dataSource as? PageCurlContainer.Coordinator)
        self.model = model
        coordinator.isReduceMotionEnabled = { false }
        try await settle(at: startSlot)
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
        EPUBDocument.defaultPageMaxPixelDimension = pixelLimit
    }

    func container(style: PageTransitionStyle) -> PageCurlContainer {
        Self.container(document: coordinator.document, slot: .constant(0), style: style)
    }

    private static func container(
        document: EPUBDocument, slot: Binding<Int>, style: PageTransitionStyle,
    ) -> PageCurlContainer {
        PageCurlContainer(
            document: document, slots: document.pages.indices.map { SpreadSlot(id: $0, pageIndices: [$0]) },
            slotsRevision: 0, currentSlotIndex: slot, direction: .rtl, transitionStyle: style, darkBackground: false,
            marginCropEnabled: false, colorAdjustment: ColorAdjustment(), tapZonesEnabled: true,
            interactionMode: .iBunkoS, onTapAction: { _ in },
        )
    }

    // MARK: On screen

    var visible: ReaderSlotViewController? {
        pages.viewControllers?.first as? ReaderSlotViewController
    }

    /// UIKit runs a cross-dissolve as a transition on the container's own layer.
    var isDissolving: Bool {
        let layer = pages.view.layer
        return (layer.animationKeys() ?? []).contains { (layer.animation(forKey: $0) as? CATransition)?.type == .fade }
    }

    func settle(at slot: Int) async throws {
        // A text chapter shows a placeholder until its off-main pagination finishes.
        if slot == Self.textSlot {
            try await coordinator.awaitPagination("text slot") {
                !coordinator.awaitsViewport && !coordinator.isPaginationPending(slot)
            }
        }
        try await waitUntil("page \(slot)") {
            !coordinator.isTransitioning && !isDissolving && coordinator.displayedSlotIndex == slot
                && visible?.slotIndex == slot && visible?.viewIfLoaded?.window != nil
        }
        XCTAssertEqual(model.slot, slot)
    }

    /// Distance of the visible page from its resting place, as currently rendered.
    func visibleOffset() throws -> CGFloat {
        let view = try XCTUnwrap(visible?.view)
        let layer = view.layer.presentation() ?? view.layer
        return layer.convert(layer.bounds, to: pages.view.layer.presentation() ?? pages.view.layer).minX
    }

    /// Slots a swipe would drag in from the left and from the right. UIKit asks for them when the drag begins.
    func swipeNeighbours() throws -> [Int?] {
        let source = try XCTUnwrap(pages.dataSource, "The pager lost its data source")
        let current = try XCTUnwrap(visible)
        return [
            source.pageViewController(pages, viewControllerBefore: current),
            source.pageViewController(pages, viewControllerAfter: current),
        ].map { ($0 as? ReaderSlotViewController)?.slotIndex }
    }
}
