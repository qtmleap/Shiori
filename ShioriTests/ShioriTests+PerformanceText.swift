@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// Regression budgets for the 100,000-character chapter. Baselines are Debug-build iPhone Simulator measurements
/// (`docs/reports/2026-12-25-test-expansion-plan.md`, section 5); the headroom absorbs slower shared runners.
private enum TextBudget {
    /// Baseline 1.69 s (1.5 – 1.9 s).
    static let coldVerticalPagination = 8000.0
    /// Baseline 1.2 ms.
    static let cacheHit = 100.0
    /// Baseline 60 ms: chapters paginate off the main thread (synchronous pagination stalled for 3.9 s).
    static let hostedStall = 1000.0
    /// Baseline 15 ms, against 380 ms spent paginating.
    static let offMainStall = 250.0
}

/// One 100,000-character Japanese chapter through the real EPUB parser, paginator, cache and page container.
@MainActor
final class PerformanceTextLoadTests: XCTestCase {
    private let phone = CGSize(width: 390, height: 844)
    private let insets = UIEdgeInsets(top: 47, left: 0, bottom: 34, right: 0)

    private static let characterCount = 100_000

    private func makeEPUB() throws -> URL {
        let sentences = [
            "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。",
            "国境の長いトンネルを抜けると雪国であった。夜の底が白くなった。",
            "「第12話だ」と言った!? 月日は百代の過客にして、行きかふ年もまた旅人なり。",
        ]
        var paragraphs: [String] = []
        var total = 0
        while total < Self.characterCount {
            let paragraph = sentences[paragraphs.count % sentences.count] + sentences[(paragraphs.count + 1) % 3]
            total += paragraph.count
            paragraphs.append("<p>\(paragraph)</p>")
        }
        let chapter = TextEPUBFixture.xhtml(title: "長編", body: paragraphs.joined())
        return try TextEPUBFixture.write(files: ["OEBPS/ch.xhtml": Data(chapter.utf8)], spine: ["ch.xhtml"])
    }

    private func chapter(of document: EPUBDocument) throws -> (title: String?, body: String) {
        let chapters = document.pages.compactMap { page -> (title: String?, body: String)? in
            guard case let .text(title, body, _) = page.content else { return nil }
            return (title, body)
        }
        return try XCTUnwrap(chapters.first, "The synthetic EPUB must parse into a text chapter")
    }

    private func layout(
        _ cache: TextPaginationCache, _ chapter: (title: String?, body: String),
        style: TextReadingStyle, size: CGSize,
    ) -> TextChapterLayout {
        cache.layout(
            pageIndex: 0, title: chapter.title, body: chapter.body, style: style,
            viewportSize: size, safeAreaInsets: insets,
        )
    }

    private func assertCoversWholeChapter(
        _ layout: TextChapterLayout, file: StaticString = #filePath, line: UInt = #line,
    ) {
        XCTAssertGreaterThan(layout.pageCount, 100, file: file, line: line)
        XCTAssertEqual(layout.pageRanges.first?.location, 0, file: file, line: line)
        XCTAssertEqual(layout.pageRanges.map(\.length).reduce(0, +), layout.text.utf16.count, file: file, line: line)
    }

    func testHundredThousandCharacterPaginationLatencyAndBoundedCache() throws {
        let url = try makeEPUB()
        defer { try? FileManager.default.removeItem(at: url) }
        var opened: EPUBDocument?
        let openTime = elapsedMilliseconds { opened = try? EPUBParser.open(url: url) }
        let chapter = try chapter(of: XCTUnwrap(opened))
        XCTAssertGreaterThanOrEqual(chapter.body.filter { !$0.isNewline }.count, Self.characterCount)

        let vertical = TextReadingStyle(vertical: true, size: 18)
        let landscape = CGSize(width: phone.height, height: phone.width)
        let memoryBefore = footprintMegabytes()
        let cache = TextPaginationCache()
        var results: [String: TextChapterLayout] = [:]
        var times: [(String, Double)] = [("parse", openTime)]
        for (name, style, size) in [
            ("cold_vertical", vertical, phone),
            ("reflow_horizontal", TextReadingStyle(vertical: false, size: 18), phone),
            ("reflow_font_24", TextReadingStyle(vertical: true, size: 24), phone),
            ("reflow_resize_landscape", vertical, landscape),
        ] {
            times.append((name, elapsedMilliseconds { results[name] = layout(cache, chapter, style: style, size: size) }))
            try assertCoversWholeChapter(XCTUnwrap(results[name]))
        }
        let cold = try XCTUnwrap(results["cold_vertical"])
        var hit: TextChapterLayout?
        let hits = 100
        let hitTime = elapsedMilliseconds {
            for _ in 0 ..< hits {
                hit = layout(cache, chapter, style: vertical, size: phone)
            }
        }
        XCTAssertTrue(hit === cold, "A repeated request must be served from the cache")
        XCTAssertGreaterThan(try XCTUnwrap(results["reflow_font_24"]).pageCount, cold.pageCount)
        times.append(("cache_hit", hitTime / Double(hits)))
        reportTelemetry("text.100k_ms", times)
        reportTelemetry("text.100k", [
            ("characters", Double(chapter.body.count)), ("pages_vertical_18", Double(cold.pageCount)),
            ("footprint_delta_mb_4_layouts", footprintMegabytes() - memoryBefore),
        ])
        let coldTime = try XCTUnwrap(times.first { $0.0 == "cold_vertical" }).1
        XCTAssertLessThan(coldTime, TextBudget.coldVerticalPagination, "cold vertical pagination")
        XCTAssertLessThan(hitTime / Double(hits), TextBudget.cacheHit, "cache hit")
        XCTAssertLessThan(hitTime / Double(hits), coldTime, "A cache hit must be cheaper than paginating")

        // Distinct keys beyond the capacity never grow the cache past it (horizontal: much cheaper to paginate).
        for size in 14 ... 25 {
            _ = layout(cache, chapter, style: TextReadingStyle(vertical: false, size: size), size: phone)
            XCTAssertLessThanOrEqual(cache.count, 8)
        }
        XCTAssertEqual(cache.count, 8)
        XCTAssertFalse(layout(cache, chapter, style: vertical, size: phone) === cold, "The oldest entry was evicted")
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
    }

    func testHundredThousandCharacterColdPaginationMetrics() throws {
        let url = try makeEPUB()
        defer { try? FileManager.default.removeItem(at: url) }
        let chapter = try chapter(of: EPUBParser.open(url: url))
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()], options: options) {
            let pages = layout(TextPaginationCache(), chapter, style: TextReadingStyle(size: 18), size: phone)
            XCTAssertGreaterThan(pages.pageCount, 100)
        }
    }

    func testAsyncPaginationLeavesTheMainThreadResponsive() async throws {
        let url = try makeEPUB()
        defer { try? FileManager.default.removeItem(at: url) }
        let chapter = try chapter(of: EPUBParser.open(url: url))
        let style = TextReadingStyle(size: 18)
        let request = TextPaginationRequest(
            pageIndex: 0, title: chapter.title, body: chapter.body, style: style,
            metrics: TextPageMetrics.make(viewportSize: phone, safeAreaInsets: insets, style: style),
        )
        let cache = TextPaginationCache()
        let probe = MainStallProbe()
        probe.start()
        let start = ContinuousClock.now
        let result = await cache.paginate(request)
        let total = milliseconds(ContinuousClock.now - start)
        probe.stop()
        reportTelemetry("text.async_pagination", [
            ("total_ms", total), ("max_gap_ms", probe.maxGapMilliseconds), ("samples", Double(probe.samples)),
        ])
        try assertCoversWholeChapter(XCTUnwrap(result))
        XCTAssertLessThan(probe.maxGapMilliseconds, total / 2, "The main thread ran while the chapter was paginated")
        XCTAssertLessThan(probe.maxGapMilliseconds, TextBudget.offMainStall, "main-thread stall while paginating")
    }

    /// Hosts the paged reader's container on the chapter, turns, reflows, resizes, then expects the document back.
    func testHundredThousandCharacterDocumentIsReleasedAfterReaderTeardown() async throws {
        let url = try makeEPUB()
        defer { try? FileManager.default.removeItem(at: url) }
        let previousPixelLimit = EPUBDocument.defaultPageMaxPixelDimension
        defer { EPUBDocument.defaultPageMaxPixelDimension = previousPixelLimit }
        let window = makePerformanceWindow()
        let memoryBefore = footprintMegabytes()
        let probe = MainStallProbe()
        probe.start()
        weak var released: EPUBDocument?
        try await hostContainer(url: url, window: window) { released = $0 }
        probe.stop()
        window.isHidden = true
        window.rootViewController = nil

        let deadline = ContinuousClock.now + .seconds(20)
        while released != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertNil(released, "The document (and its paginated layouts) must not outlive the reader")
        reportTelemetry("text.hosted", [
            ("max_gap_ms", probe.maxGapMilliseconds), ("over_100ms", Double(probe.stallsOver100)),
            ("samples", Double(probe.samples)), ("footprint_delta_mb_after_teardown", footprintMegabytes() - memoryBefore),
        ])
        XCTAssertLessThan(probe.maxGapMilliseconds, TextBudget.hostedStall, "main-thread stall while hosted")
    }

    /// The page under the cursor is on screen, laid out for the current style and window, and no turn is running.
    private func isSettled(_ coordinator: PageCurlContainer.Coordinator, _ pages: UIPageViewController) -> Bool {
        guard let window = pages.view.window,
              let visible = pages.viewControllers?.first as? ReaderSlotViewController else { return false }
        return !coordinator.isTransitioning && visible.textLayout != nil && visible.page == coordinator.displayedPage
            && visible.textGeneration == coordinator.textGeneration
            && coordinator.viewportSize == pages.view.bounds.size && coordinator.viewportInsets == window.safeAreaInsets
    }

    /// After a reflow: the saved position is untouched, and the page on screen is the one of the new layout holding it.
    private func assertKeepsPosition(
        _ anchor: Double, _ coordinator: PageCurlContainer.Coordinator, _ pages: UIPageViewController,
        file: StaticString = #filePath, line: UInt = #line,
    ) throws -> TextChapterLayout {
        let position = try XCTUnwrap(coordinator.currentTextPosition(), file: file, line: line)
        let layout = try XCTUnwrap(coordinator.textLayout(forSlot: 0), file: file, line: line)
        let visible = try XCTUnwrap(pages.viewControllers?.first as? ReaderSlotViewController, file: file, line: line)
        let index = position.subPageIndex
        XCTAssertEqual(position.progress, anchor, "Reflowing must not move the position", file: file, line: line)
        XCTAssertLessThanOrEqual(layout.progress(forPageIndex: index), anchor, file: file, line: line)
        XCTAssertLessThan(index + 1, layout.pageCount, file: file, line: line)
        XCTAssertGreaterThan(layout.progress(forPageIndex: index + 1), anchor, file: file, line: line)
        XCTAssertEqual(position.subPageCount, layout.pageCount, file: file, line: line)
        XCTAssertEqual(visible.textPageIndex, index, file: file, line: line)
        XCTAssertTrue(visible.textLayout === layout, "Stale layout on screen", file: file, line: line)
        XCTAssertEqual(layout.metrics.viewportSize, pages.view.bounds.size, file: file, line: line)
        let viewport = CGRect(origin: .zero, size: layout.metrics.viewportSize)
        XCTAssertTrue(viewport.contains(layout.textRect), "Text outside the page", file: file, line: line)
        return layout
    }

    /// Edge to edge, as `ReaderView` hosts it.
    private func fullScreen(_ container: PageCurlContainer) -> some View {
        container.ignoresSafeArea()
    }

    /// Keeps every strong reference to the document inside this scope.
    private func hostContainer(url: URL, window: UIWindow, opened: (EPUBDocument) -> Void) async throws {
        let document = try EPUBParser.open(url: url)
        opened(document)
        let slots = SpreadLayoutEngine.buildSlots(
            pageCount: document.pageCount, isDoublePage: false, singleCoverPage: true, spreadShift: false,
            widePageIndices: [], textPageIndices: document.textPageIndices(),
        )
        var container = PageCurlContainer(
            document: document, slots: slots, slotsRevision: 1, currentSlotIndex: .constant(0), direction: .rtl,
            transitionStyle: .curl, darkBackground: false, marginCropEnabled: false, colorAdjustment: .init(),
            tapZonesEnabled: true, interactionMode: .books, textProgressStore: TextProgressStore(),
            onTapAction: { _ in },
        )
        var controller: PageCurlController?
        container.onControllerReady = { controller = $0 }
        let host = UIHostingController(rootView: fullScreen(container))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        try await waitUntil("page container") { host.children.contains { $0 is UIPageViewController } }
        let pages = try XCTUnwrap(host.children.compactMap { $0 as? UIPageViewController }.first)
        let coordinator = try XCTUnwrap(pages.dataSource as? PageCurlContainer.Coordinator)
        try await coordinator.awaitPagination("first layout") {
            coordinator.textLayout(forSlot: 0) != nil && coordinator.viewportSize == pages.view.bounds.size
        }
        try await waitUntil("first page at its final size") { isSettled(coordinator, pages) }
        // One entry per distinct pagination of the chapter: more than one means opening paginated it repeatedly.
        reportTelemetry("text.hosted_open", [("paginations", Double(coordinator.textPagination.count))])
        let turner = try XCTUnwrap(controller)
        var visited = [coordinator.displayedPage.subPageIndex]
        for turn in 1 ... 5 {
            let source = coordinator.displayedPage
            turner.step(by: 1)
            try await waitUntil("page turn \(turn)") {
                coordinator.displayedPage != source && isSettled(coordinator, pages)
            }
            visited.append(coordinator.displayedPage.subPageIndex)
        }
        XCTAssertEqual(visited, Array(0 ... 5), "Every turn shows the next page")
        let turned = try XCTUnwrap(turner.currentTextPosition(), "A text page is on screen")
        XCTAssertGreaterThan(turned.subPageCount, 100)
        XCTAssertGreaterThan(turned.progress, 0)

        let style = TextReadingStyle(vertical: false, size: 22)
        container.textStyle = style
        host.rootView = fullScreen(container)
        try await coordinator.awaitPagination("restyled layout") {
            coordinator.textLayoutKey?.style == style && coordinator.textLayout(forSlot: 0) != nil
        }
        try await waitUntil("restyled page") {
            coordinator.textLayoutKey?.style == style && isSettled(coordinator, pages)
        }
        let restyled = try assertKeepsPosition(turned.progress, coordinator, pages)
        XCTAssertFalse(restyled.vertical)
        XCTAssertGreaterThan(restyled.pageCount, turned.subPageCount, "Horizontal 22 pt needs more pages than vertical 18 pt")

        let landscape = CGSize(width: 844, height: 390)
        window.frame.size = landscape
        window.layoutIfNeeded()
        try await coordinator.awaitPagination("landscape layout") {
            coordinator.viewportSize == landscape && coordinator.textLayout(forSlot: 0) != nil
        }
        try await waitUntil("landscape page") {
            coordinator.viewportSize == landscape && isSettled(coordinator, pages)
        }
        let rotated = try assertKeepsPosition(turned.progress, coordinator, pages)
        XCTAssertEqual(rotated.metrics.viewportSize, landscape)
        XCTAssertNotEqual(rotated.pageCount, restyled.pageCount, "A new viewport moves the page breaks")
    }
}
