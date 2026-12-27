@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// A downward drag as UIKit reports it mid-gesture, so the reader's real dismiss gate can be asked about it.
private final class DownwardPan: UIPanGestureRecognizer {
    override func velocity(in _: UIView?) -> CGPoint {
        CGPoint(x: 0, y: 600)
    }
}

/// SwiftUI only builds its accessibility tree while an assistive client is attached. UI automation switches this
/// flag on for XCUITest; an in-process test has to do the same (simulator only, private libAccessibility symbols).
enum AutomationAccessibility {
    private typealias Getter = @convention(c) () -> Int32
    private typealias Setter = @convention(c) (Int32) -> Void

    /// Turns the flag on and returns a closure that puts the previous value back.
    static func enable() throws -> () -> Void {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let handle = try XCTUnwrap(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW), "libAccessibility")
        let get = try unsafeBitCast(XCTUnwrap(dlsym(handle, "_AXSAutomationEnabled")), to: Getter.self)
        let set = try unsafeBitCast(XCTUnwrap(dlsym(handle, "_AXSSetAutomationEnabled")), to: Setter.self)
        let previous = get()
        set(1)
        return { set(previous) }
    }
}

/// Depth-first search of what an assistive client would see under `node`.
@MainActor
func findAccessibilityElement(in node: NSObject, where matches: (NSObject) -> Bool) -> NSObject? {
    if matches(node) {
        return node
    }
    var children: [NSObject] = []
    if let elements = node.accessibilityElements {
        children = elements.compactMap { $0 as? NSObject }
    } else {
        let count = node.accessibilityElementCount()
        if count != NSNotFound {
            children = (0 ..< count).compactMap { node.accessibilityElement(at: $0) as? NSObject }
        }
    }
    if children.isEmpty, let view = node as? UIView {
        children = view.subviews
    }
    for child in children {
        if let found = findAccessibilityElement(in: child, where: matches) {
            return found
        }
    }
    return nil
}

/// The real `ReaderView`, presented full screen over a plain controller, on a synthetic right-to-left CBZ (or, with
/// `textChapter`, an EPUB whose only page is that chapter).
@MainActor
final class ReaderJourney {
    static let pageCount = 6

    let environment = ShelfEnvironment()
    let book: MangaItem
    private let window = makePerformanceWindow()
    private let root = UIViewController()
    private let fileURL: URL
    private let pixelLimit = EPUBDocument.defaultPageMaxPixelDimension
    private let restoreAccessibility: () -> Void

    var library: LibraryStore {
        environment.library
    }

    init(textChapter: String? = nil) throws {
        let fileName = "journey-\(UUID().uuidString).\(textChapter == nil ? "cbz" : "epub")"
        try FileManager.default.createDirectory(
            at: environment.downloads.booksDirectory, withIntermediateDirectories: true,
        )
        fileURL = environment.downloads.booksDirectory.appendingPathComponent(fileName)
        if let textChapter {
            let chapter = TextEPUBFixture.xhtml(title: "Book", body: textChapter)
            let source = try TextEPUBFixture.write(files: ["OEBPS/ch.xhtml": Data(chapter.utf8)], spine: ["ch.xhtml"])
            try FileManager.default.moveItem(at: source, to: fileURL)
        } else {
            let pages = (1 ... Self.pageCount).map { ("page\($0).png", TextEPUBFixture.pngData()) }
            try StoredZIPWriter.archive(pages).write(to: fileURL)
        }
        book = MangaItem(id: fileName, title: "Journey", localFileName: fileName)
        restoreAccessibility = try AutomationAccessibility.enable()
        library.books = [book]

        var settings = library.settingsStore.settings
        settings.readingDirection = .rtl
        settings.spreadMode = .single
        settings.layoutMode = .paged
        settings.transitionStyle = .slide
        settings.interactionMode = .iBunkoS
        settings.tapZonesEnabled = true
        library.settingsStore.settings = settings

        window.rootViewController = root
        window.makeKeyAndVisible()
    }

    func tearDown() {
        root.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        restoreAccessibility()
        EPUBDocument.defaultPageMaxPixelDimension = pixelLimit
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Driving the reader

    var reader: UIViewController? {
        root.presentedViewController
    }

    func open() async throws -> PageCurlContainer.Coordinator {
        let view = ReaderView(book: library.live(book), initialPage: nil)
        let host = UIHostingController(rootView: environment.root(view))
        host.modalPresentationStyle = .fullScreen
        root.present(host, animated: false)
        try await waitUntil("reader pages") { coordinator?.currentController()?.viewIfLoaded?.window != nil }
        return try XCTUnwrap(coordinator)
    }

    private var coordinator: PageCurlContainer.Coordinator? {
        func container(in controller: UIViewController) -> UIPageViewController? {
            if let pages = controller as? UIPageViewController {
                return pages
            }
            return controller.children.lazy.compactMap { container(in: $0) }.first
        }
        return reader.flatMap { container(in: $0) }?.dataSource as? PageCurlContainer.Coordinator
    }

    var currentDirection: ReadingDirection? {
        coordinator?.parent.direction
    }

    /// A tap in one of the page's zones, delivered the way the slot controller delivers it to `ReaderView`.
    func tap(_ action: ReaderTapAction) throws {
        let controller = try XCTUnwrap(coordinator?.currentController())
        try XCTUnwrap(controller.onTapAction)(action)
    }

    /// Presses the button VoiceOver would find under `label`, in the reader or in a sheet above it.
    func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        var button: NSObject?
        try await waitUntil("button \(label)", file: file, line: line) {
            button = Self.button(labelled: label, in: window)
            return button != nil
        }
        XCTAssertTrue(try XCTUnwrap(button).accessibilityActivate(), "\(label) did nothing", file: file, line: line)
    }

    /// The confirmation dialog on top of everything, if one is up.
    private var confirmation: UIAlertController? {
        var top = root.presentedViewController
        while let next = top?.presentedViewController {
            top = next
        }
        return top as? UIAlertController
    }

    /// Waits until the dialog is up and has stopped animating: its buttons ignore activation before that.
    func presentedConfirmation() async throws -> UIAlertController {
        try await waitUntil("confirmation dialog") {
            confirmation?.viewIfLoaded?.window != nil && confirmation?.isBeingPresented == false
                && confirmation?.transitionCoordinator == nil
        }
        return try XCTUnwrap(confirmation)
    }

    /// Chooses the dialog's destructive action across iOS 18 and iOS 26.
    func confirmDestructiveAction(_ label: String) async throws {
        let alert = try await presentedConfirmation()
        let action = try XCTUnwrap(alert.actions.first { $0.title == label && $0.style == .destructive }, label)
        let choose = NSSelectorFromString("_dismissWithAction:")
        if alert.responds(to: choose) {
            alert.perform(choose, with: action)
        } else if let button = Self.button(labelled: label, in: alert.view), button.accessibilityActivate() {
            // Activated via accessibility on iOS 18 action sheets.
        } else {
            alert.dismiss(animated: false)
            if let rawHandler = action.value(forKey: "handler") {
                typealias ActionHandler = @convention(block) (UIAlertAction) -> Void
                let handler = unsafeBitCast(rawHandler as AnyObject, to: ActionHandler.self)
                handler(action)
            }
        }
        try await waitUntil("confirmation dismissal") { confirmation == nil }
    }

    /// Leaves the confirmation dialog without confirming across iOS 18 and iOS 26.
    func cancelConfirmation() async throws {
        let alert = try await presentedConfirmation()
        let cancelAction = alert.actions.first { $0.style == .cancel }
        let choose = NSSelectorFromString("_dismissWithAction:")
        if let cancelAction, alert.responds(to: choose) {
            alert.perform(choose, with: cancelAction)
        } else {
            alert.dismiss(animated: false)
            if let cancelAction, let rawHandler = cancelAction.value(forKey: "handler") {
                typealias ActionHandler = @convention(block) (UIAlertAction) -> Void
                let handler = unsafeBitCast(rawHandler as AnyObject, to: ActionHandler.self)
                handler(cancelAction)
            }
        }
        try await waitUntil("confirmation dismissal") { confirmation == nil }
    }

    /// Rows below a sheet's medium detent are not built (iOS 26), so VoiceOver finds them only once it is expanded.
    func expandSheet() async throws {
        try await waitUntil("sheet") { reader?.presentedViewController?.sheetPresentationController != nil }
        reader?.presentedViewController?.sheetPresentationController?.selectedDetentIdentifier = .large
    }

    /// Whether VoiceOver would find a button under `label`.
    func hasButton(_ label: String) -> Bool {
        Self.button(labelled: label, in: window) != nil
    }

    private static func button(labelled label: String, in node: NSObject) -> NSObject? {
        findAccessibilityElement(in: node) { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) }
    }

    func close() async throws {
        try await press(String(localized: "戻る"))
        try await waitUntil("reader dismissal") { reader == nil }
    }
}

@MainActor
final class ReaderJourneyUITests: XCTestCase {
    private func makeJourney() throws -> ReaderJourney {
        let journey = try ReaderJourney()
        addTeardownBlock { @MainActor in journey.tearDown() }
        return journey
    }

    private func slot(_ controller: UIViewController?) -> Int? {
        (controller as? ReaderSlotViewController)?.slotIndex
    }

    /// The pages a swipe would reveal from the left and from the right edge.
    private func swipeNeighbours(_ coordinator: PageCurlContainer.Coordinator) throws -> (left: Int?, right: Int?) {
        let pages = try XCTUnwrap(coordinator.pageViewController)
        let current = try XCTUnwrap(coordinator.currentController())
        return (
            slot(coordinator.pageViewController(pages, viewControllerBefore: current)),
            slot(coordinator.pageViewController(pages, viewControllerAfter: current)),
        )
    }

    private func turnPage(_ journey: ReaderJourney, _ coordinator: PageCurlContainer.Coordinator, to page: Int) async throws {
        try journey.tap(.nextPage)
        try await waitUntil("page \(page)") {
            coordinator.displayedSlotIndex == page && !coordinator.isTransitioning
                && slot(coordinator.pageViewController?.viewControllers?.first) == page
        }
    }

    /// Swipe-down closes the book only while the page is not zoomed (a zoomed page pans instead).
    private func assertZoomBlocksSwipeToDismiss(_ coordinator: PageCurlContainer.Coordinator) async throws {
        let pages = try XCTUnwrap(coordinator.pageViewController)
        let pan = try XCTUnwrap(pages.view.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }
            .first { $0.delegate === coordinator })
        object_setClass(pan, DownwardPan.self)
        let controller = try XCTUnwrap(coordinator.currentController())
        let scroll = try XCTUnwrap(controller.view.allSubviews(of: UIScrollView.self).first)
        try await waitUntil("zoomable page") { scroll.maximumZoomScale > 1.5 && !controller.isZoomed }
        XCTAssertTrue(coordinator.gestureRecognizerShouldBegin(pan), "An unzoomed page can be swiped away")

        scroll.setZoomScale(2, animated: false)
        XCTAssertTrue(controller.isZoomed)
        XCTAssertFalse(coordinator.gestureRecognizerShouldBegin(pan), "A zoomed page must not close the book")

        scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
        XCTAssertTrue(coordinator.gestureRecognizerShouldBegin(pan))
    }

    func testReadBookmarkReconfigureAndReopenKeepsPageBookmarkAndDirection() async throws {
        let journey = try makeJourney()
        let library = journey.library
        var coordinator = try await journey.open()
        XCTAssertEqual(coordinator.displayedSlotIndex, 0)
        XCTAssertEqual(coordinator.parent.direction, .rtl)

        try await turnPage(journey, coordinator, to: 1)
        try await turnPage(journey, coordinator, to: 2)
        var neighbours = try swipeNeighbours(coordinator)
        XCTAssertEqual(neighbours.left, 3, "Right to left: the next page comes from the left")
        XCTAssertEqual(neighbours.right, 1)

        try await assertZoomBlocksSwipeToDismiss(coordinator)

        // Bookmark the page through the HUD and the editor sheet.
        try journey.tap(.toggleHUD)
        try await journey.press(String(localized: "しおり"))
        try await journey.press(String(localized: "保存"))
        try await waitUntil("bookmark") {
            library.readingState.bookmark(forBookId: journey.book.id, pageIndex: 2) != nil
                && journey.reader?.presentedViewController == nil
        }

        // Change the binding direction in the reader's settings sheet.
        try await journey.press(String(localized: "リーダー設定"))
        var control: UISegmentedControl?
        try await waitUntil("direction picker") {
            control = journey.reader?.presentedViewController?.view.allSubviews(of: UISegmentedControl.self)
                .first { picker in
                    (0 ..< picker.numberOfSegments).contains { picker.titleForSegment(at: $0) == ReadingDirection.ltr.label }
                }
            return control != nil
        }
        let picker = try XCTUnwrap(control)
        picker.selectedSegmentIndex = try XCTUnwrap((0 ..< picker.numberOfSegments).first {
            picker.titleForSegment(at: $0) == ReadingDirection.ltr.label
        })
        picker.sendActions(for: .valueChanged)
        try await waitUntil("left-to-right pages") {
            library.live(journey.book).preferredDirection == .ltr && journey.currentDirection == .ltr
        }
        try await journey.press(String(localized: "完了"))
        try await waitUntil("settings dismissal") { journey.reader?.presentedViewController == nil }

        try await journey.close()
        XCTAssertEqual(library.readingState.state(for: library.live(journey.book)).currentPage, 2)

        coordinator = try await journey.open()
        XCTAssertEqual(coordinator.displayedSlotIndex, 2, "Reopens where the reader left")
        XCTAssertEqual(coordinator.parent.direction, .ltr, "The book keeps its own binding direction")
        neighbours = try swipeNeighbours(coordinator)
        XCTAssertEqual(neighbours.left, 1)
        XCTAssertEqual(neighbours.right, 3)
        XCTAssertNotNil(library.readingState.bookmark(forBookId: journey.book.id, pageIndex: 2))
        XCTAssertEqual(library.settingsStore.settings.readingDirection, .rtl, "The global default is untouched")
        // The reopened page shows its ribbon: pressing the HUD button edits it rather than adding another.
        try journey.tap(.toggleHUD)
        try await journey.press(String(localized: "しおり"))
        try await journey.expandSheet()
        try await journey.press(String(localized: "しおりを外す"))
        try await journey.cancelConfirmation()
        XCTAssertNotNil(
            library.readingState.bookmark(forBookId: journey.book.id, pageIndex: 2), "Cancelling keeps the bookmark",
        )

        try await journey.press(String(localized: "しおりを外す"))
        try await journey.confirmDestructiveAction(String(localized: "しおりを削除"))
        try await waitUntil("bookmark removal") {
            library.readingState.bookmark(forBookId: journey.book.id, pageIndex: 2) == nil
        }
    }
}
