@testable import Shiori
import ShioriCore
import UIKit
import WebKit
import XCTest

// MARK: - Fixture

/// Hosts one real `TextChapterView` (WKWebView, real CSS) in a hidden window of a fixed size.
///
/// Every wait is condition based: the polling loop only exits once WebKit has finished loading
/// (`alpha == 1`) and the scroll view has been quiet (same size, offset and bounds) for several consecutive polls,
/// so results never depend on a fixed sleep. The only time-based piece is the generous upper bound.
@MainActor
private final class TextLayoutFixture {
    struct Snapshot: Equatable {
        var contentSize: CGSize
        var contentOffset: CGPoint
        var boundsSize: CGSize
        var alpha: CGFloat
    }

    nonisolated static let portrait = CGSize(width: 390, height: 844)
    static let landscape = CGSize(width: 844, height: 390)

    /// Position tolerance in points (offsets are rounded to whole points by `TextScrollGeometry`).
    static let pixelTolerance: CGFloat = 1.5
    /// Progress tolerance; the shortest scroll span used here is thousands of points long.
    static let progressTolerance = 0.01

    private static let pollInterval: Duration = .milliseconds(50)
    private static let requiredQuietPolls = 4
    private static let timeout: Duration = .seconds(30)

    /// About 13,000 characters of Japanese text so the chapter spans many screens in both writing modes.
    static let body: String = {
        let sentences: [String] = [
            "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。",
            "何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。",
            "国境の長いトンネルを抜けると雪国であった。夜の底が白くなった。",
            "メロスは激怒した。必ず、かの邪智暴虐の王を除かなければならぬと決意した。",
            "月日は百代の過客にして、行きかふ年もまた旅人なり。",
        ]
        // Explicit types and small steps: one chained expression is too much for the type checker of Xcode 26.3.
        let paragraphs: [String] = (1 ... 160).map { (index: Int) -> String in
            let first: String = sentences[index % sentences.count]
            let second: String = sentences[(index + 2) % sentences.count]
            return "第\(index)節。\(first)\(second)"
        }
        return paragraphs.joined(separator: "\n")
    }()

    let window: UIWindow
    let view: TextChapterView
    private let palette = TextChapterPalette(darkBackground: false, warmth: 0)

    init(size: CGSize = TextLayoutFixture.portrait) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        // Larger than both orientations, so resizing the chapter view never depends on the window.
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        view = TextChapterView(frame: CGRect(origin: .zero, size: size))
        window.addSubview(view)
        window.isHidden = false
        view.layoutIfNeeded()
    }

    func tearDown() {
        view.removeFromSuperview()
        window.isHidden = true
    }

    var scroll: UIScrollView {
        view.webView.scrollView
    }

    var geometry: TextScrollGeometry {
        view.geometry
    }

    var snapshot: Snapshot {
        Snapshot(
            contentSize: scroll.contentSize,
            contentOffset: scroll.contentOffset,
            boundsSize: scroll.bounds.size,
            alpha: view.webView.alpha,
        )
    }

    func content(vertical: Bool, size: Int) -> TextChapterView.Content {
        TextChapterView.Content(
            title: "第一章 風の吹く丘",
            body: Self.body,
            style: TextReadingStyle(vertical: vertical, font: .mincho, size: size),
            palette: palette,
        )
    }

    func resize(to size: CGSize) {
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutIfNeeded()
    }

    func isNear(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) <= Self.pixelTolerance
    }

    /// Current reading progress derived from the live scroll offset.
    var offsetProgress: Double {
        geometry.progress(at: scroll.contentOffset)
    }

    func isNearProgress(_ target: Double) -> Bool {
        abs(offsetProgress - target) <= Self.progressTolerance
    }

    /// Polls until the web view is loaded and quiet and `predicate` holds. Records a failure on timeout.
    func waitUntilSettled(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        until predicate: () -> Bool = { true },
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: Self.timeout)
        var previous: Snapshot?
        var quietPolls = 0
        while clock.now < deadline {
            let current = snapshot
            quietPolls = current == previous ? quietPolls + 1 : 0
            previous = current
            if quietPolls >= Self.requiredQuietPolls, current.alpha >= 1, current.contentSize.width > 0, predicate() {
                return true
            }
            try? await Task.sleep(for: Self.pollInterval)
        }
        XCTFail("Timed out waiting for \(what); last state: \(String(describing: previous))", file: file, line: line)
        return false
    }
}

// MARK: - Tests

@MainActor
extension ShioriTests {
    /// Vertical (縦書き) chapters open at the right edge, read leftwards and can be scrolled to the far end.
    func testTextLayoutVerticalChapterOpensAtRightEdgeAndScrollsToEnd() async {
        let fixture = TextLayoutFixture()
        defer { fixture.tearDown() }
        let viewport = TextLayoutFixture.portrait

        fixture.view.render(fixture.content(vertical: true, size: 18))
        let opened = await fixture.waitUntilSettled("vertical chapter to open at its right edge") {
            fixture.geometry.maxOffset > 0 && fixture.isNear(fixture.scroll.contentOffset.x, fixture.geometry.maxOffset)
        }
        guard opened else { return }

        // Horizontal geometry: wide content, viewport-high columns, nothing to scroll vertically.
        let geometry = fixture.geometry
        XCTAssertTrue(geometry.vertical)
        XCTAssertEqual(fixture.scroll.bounds.size, viewport)
        XCTAssertGreaterThan(fixture.scroll.contentSize.width, viewport.width * 4, "Long text must span many screens")
        XCTAssertLessThanOrEqual(fixture.scroll.contentSize.height, viewport.height + TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(geometry.maxOffset, fixture.scroll.contentSize.width - viewport.width, accuracy: 0.001)
        XCTAssertEqual(fixture.scroll.contentOffset.x, geometry.maxOffset, accuracy: TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(fixture.scroll.contentOffset.y, 0, accuracy: TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(fixture.view.progress, 0, accuracy: 0.0001)
        XCTAssertEqual(fixture.offsetProgress, 0, accuracy: TextLayoutFixture.progressTolerance)

        // Reading forward moves left; the right edge has no previous page.
        let forward = geometry.pagedOffset(from: fixture.scroll.contentOffset, forward: true)
        XCTAssertNotNil(forward)
        XCTAssertLessThan(forward?.x ?? .infinity, fixture.scroll.contentOffset.x)
        XCTAssertNil(geometry.pagedOffset(from: fixture.scroll.contentOffset, forward: false))

        // Scrolls to the end of the chapter (left edge).
        fixture.view.moveToBoundary(atEnd: true)
        let reachedEnd = await fixture.waitUntilSettled("vertical chapter to reach its left edge") {
            fixture.isNear(fixture.scroll.contentOffset.x, 0)
        }
        guard reachedEnd else { return }
        XCTAssertEqual(fixture.view.progress, 1, accuracy: 0.0001)
        XCTAssertEqual(fixture.offsetProgress, 1, accuracy: TextLayoutFixture.progressTolerance)
        XCTAssertNil(fixture.geometry.pagedOffset(from: fixture.scroll.contentOffset, forward: true))
        XCTAssertNotNil(fixture.geometry.pagedOffset(from: fixture.scroll.contentOffset, forward: false))

        // ...and back to the right edge, the start of the chapter.
        fixture.view.moveToBoundary(atEnd: false)
        let reachedStart = await fixture.waitUntilSettled("vertical chapter to return to its right edge") {
            fixture.isNear(fixture.scroll.contentOffset.x, fixture.geometry.maxOffset)
        }
        guard reachedStart else { return }
        XCTAssertEqual(fixture.view.progress, 0, accuracy: 0.0001)
    }

    /// A font size change reflows the chapter (more columns) yet keeps the proportional reading position.
    func testTextLayoutFontSizeChangePreservesProportionalPosition() async {
        let fixture = TextLayoutFixture()
        defer { fixture.tearDown() }
        let target = 0.4

        fixture.view.render(fixture.content(vertical: true, size: 18))
        guard await fixture.waitUntilSettled("vertical chapter to open", until: { fixture.geometry.maxOffset > 0 })
        else { return }
        let narrowWidth = fixture.scroll.contentSize.width

        fixture.view.render(fixture.content(vertical: true, size: 18), progress: target)
        let moved = await fixture.waitUntilSettled("chapter to reach \(target) progress") {
            fixture.isNearProgress(target)
        }
        guard moved else { return }

        fixture.view.render(fixture.content(vertical: true, size: 26))
        let reflowed = await fixture.waitUntilSettled("larger font to reflow with the position kept") {
            fixture.scroll.contentSize.width > narrowWidth + 1 && fixture.isNearProgress(target)
        }
        guard reflowed else { return }

        let geometry = fixture.geometry
        XCTAssertTrue(geometry.vertical)
        XCTAssertGreaterThan(fixture.scroll.contentSize.width, narrowWidth, "A larger font needs more columns")
        XCTAssertEqual(fixture.view.progress, target, accuracy: 0.0001)
        XCTAssertEqual(fixture.offsetProgress, target, accuracy: TextLayoutFixture.progressTolerance)
        XCTAssertEqual(
            fixture.scroll.contentOffset.x,
            geometry.offset(for: target).x,
            accuracy: TextLayoutFixture.pixelTolerance,
        )
        XCTAssertEqual(fixture.scroll.contentOffset.y, 0, accuracy: TextLayoutFixture.pixelTolerance)
    }

    /// Switching to horizontal text, resizing the viewport and switching back keeps the proportional position.
    func testTextLayoutStyleSwitchAndResizePreserveProportionalPosition() async {
        let fixture = TextLayoutFixture()
        defer { fixture.tearDown() }
        let target = 0.4
        let portrait = TextLayoutFixture.portrait
        let landscape = TextLayoutFixture.landscape

        fixture.view.render(fixture.content(vertical: true, size: 18), progress: target)
        guard await fixture.waitUntilSettled("vertical chapter at \(target) progress", until: {
            fixture.geometry.maxOffset > 0 && fixture.isNearProgress(target)
        }) else { return }

        // Vertical -> horizontal: the scroll axis flips to the vertical direction.
        fixture.view.render(fixture.content(vertical: false, size: 18))
        guard await fixture.waitUntilSettled("horizontal chapter with the position kept", until: {
            !fixture.geometry.vertical
                && fixture.scroll.contentSize.height > portrait.height * 4
                && fixture.isNearProgress(target)
        }) else { return }
        XCTAssertLessThanOrEqual(fixture.scroll.contentSize.width, portrait.width + TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(fixture.scroll.contentOffset.x, 0, accuracy: TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(
            fixture.scroll.contentOffset.y,
            fixture.geometry.offset(for: target).y,
            accuracy: TextLayoutFixture.pixelTolerance,
        )
        XCTAssertEqual(fixture.view.progress, target, accuracy: 0.0001)
        let portraitHeight = fixture.scroll.contentSize.height

        // Resize the viewport (rotation): wider lines, so the content height changes but the position holds.
        fixture.resize(to: landscape)
        guard await fixture.waitUntilSettled("horizontal chapter to reflow for the landscape viewport", until: {
            fixture.scroll.bounds.size == landscape
                && fixture.scroll.contentSize.height != portraitHeight
                && fixture.isNearProgress(target)
        }) else { return }
        XCTAssertLessThanOrEqual(fixture.scroll.contentSize.width, landscape.width + TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(fixture.scroll.contentOffset.x, 0, accuracy: TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(
            fixture.scroll.contentOffset.y,
            fixture.geometry.offset(for: target).y,
            accuracy: TextLayoutFixture.pixelTolerance,
        )
        XCTAssertEqual(fixture.view.progress, target, accuracy: 0.0001)

        // Horizontal -> vertical in the new viewport: columns are viewport high, the chapter scrolls sideways.
        fixture.view.render(fixture.content(vertical: true, size: 18))
        guard await fixture.waitUntilSettled("vertical chapter in the landscape viewport", until: {
            fixture.geometry.vertical
                && fixture.geometry.maxOffset > 0
                && fixture.isNearProgress(target)
        }) else { return }
        let geometry = fixture.geometry
        XCTAssertGreaterThan(fixture.scroll.contentSize.width, landscape.width * 4)
        XCTAssertLessThanOrEqual(fixture.scroll.contentSize.height, landscape.height + TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(
            fixture.scroll.contentOffset.x,
            geometry.offset(for: target).x,
            accuracy: TextLayoutFixture.pixelTolerance,
        )
        XCTAssertEqual(fixture.scroll.contentOffset.y, 0, accuracy: TextLayoutFixture.pixelTolerance)
        XCTAssertEqual(fixture.view.progress, target, accuracy: 0.0001)
    }
}
