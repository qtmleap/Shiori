@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// Regression budgets for the 1,000-book shelf. Baselines are Debug-build iPhone Simulator measurements
/// (`docs/reports/2026-12-25-test-expansion-plan.md`, section 5); the headroom absorbs slower shared runners.
private enum ShelfBudget {
    /// Baseline 104 ms.
    static let coldDerivation = 1500.0
    /// Single search / filter / sort / grouping. Baseline 0.5 – 9 ms.
    static let query = 250.0
    /// Typed query to updated results, including the 150 ms debounce. Baseline 225 ms.
    static let liveSearch = 1500.0
    /// Longest main-thread gap while the shelf first renders. Baseline 168 ms.
    static let firstRenderStall = 1500.0
    /// Longest main-thread gap while scrolling, searching or toggling. Baseline 33 – 61 ms;
    /// 1,000 ms headroom absorbs shared GitHub-hosted Simulator keyboard/RTI spin-up jitter.
    static let interactionStall = 1000.0
}

/// Production-scale load on synthetic data. The numbers are reported as `TELEMETRY` lines and the worst samples are
/// held to `ShelfBudget`.
@MainActor
final class PerformanceLoadTests: XCTestCase {
    private var metrics: [any XCTMetric] { [XCTClockMetric(), XCTCPUMetric(), XCTMemoryMetric()] }

    private var manualOptions: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        return options
    }

    // MARK: - 1,000-book shelf

    private func query(
        _ library: LibraryStore, _ search: String = "", _ filter: ShelfFilter = .all,
        _ order: ShelfSortOrder = .recentlyRead,
    ) -> [MangaItem] {
        library.filteredBooks(shelfId: nil, filter: filter, searchText: search, sortOrder: order)
    }

    /// Every query the shelf runs, with its exact result size so no work can be skipped unnoticed.
    private func assertShelfQueries(_ library: LibraryStore) {
        XCTAssertEqual(query(library).count, SyntheticShelf.bookCount)
        XCTAssertEqual(query(library, "シリーズ007").count, SyntheticShelf.booksInSeries007)
        XCTAssertEqual(query(library, "作者07").count, SyntheticShelf.booksByAuthor07)
        XCTAssertEqual(query(library, "", .favorites).count, SyntheticShelf.favorites)
        XCTAssertEqual(query(library, "", .completed, .titleAscending).count, SyntheticShelf.completed)
        XCTAssertEqual(library.groupIntoSeries(query(library)).count, SyntheticShelf.seriesCount)
    }

    func testThousandBookColdDerivationAndQueryLatency() {
        let books = SyntheticShelf.books()
        var derivation: [Double] = []
        var search: [Double] = []
        var filter: [Double] = []
        var sort: [Double] = []
        var grouping: [Double] = []
        for _ in 0 ..< 5 {
            // A fresh store each time: the `books` setter reuses derived keys of unchanged books.
            let library = ShelfEnvironment().library
            derivation.append(elapsedMilliseconds { library.books = books })
            var matches: [MangaItem] = []
            search.append(elapsedMilliseconds { matches = query(library, "シリーズ007") })
            XCTAssertEqual(matches.count, SyntheticShelf.booksInSeries007)
            filter.append(elapsedMilliseconds { matches = query(library, "", .favorites) })
            XCTAssertEqual(matches.count, SyntheticShelf.favorites)
            sort.append(elapsedMilliseconds { matches = query(library, "", .all, .titleAscending) })
            XCTAssertEqual(matches.count, SyntheticShelf.bookCount)
            var groups = 0
            grouping.append(elapsedMilliseconds { groups = library.groupIntoSeries(matches).count })
            XCTAssertEqual(groups, SyntheticShelf.seriesCount)
            XCTAssertEqual(library.catalog.allSeriesGroups.count, SyntheticShelf.seriesCount)
            assertShelfQueries(library)
        }
        reportTelemetry("shelf.pipeline_median_ms", [
            ("cold_derivation", median(derivation)), ("search", median(search)), ("filter", median(filter)),
            ("title_sort_1000", median(sort)), ("series_grouping_1000", median(grouping)),
        ])
        XCTAssertLessThan(derivation.max() ?? .infinity, ShelfBudget.coldDerivation, "cold derivation")
        for (name, samples) in [("search", search), ("filter", filter), ("sort", sort), ("grouping", grouping)] {
            XCTAssertLessThan(samples.max() ?? .infinity, ShelfBudget.query, name)
        }
    }

    func testThousandBookDerivationAndQueryMetrics() {
        let books = SyntheticShelf.books()
        measure(metrics: metrics, options: manualOptions) {
            let library = ShelfEnvironment().library
            startMeasuring()
            library.books = books
            let found = query(library, "シリーズ007").count
            let groups = library.groupIntoSeries(query(library, "", .all, .titleAscending)).count
            stopMeasuring()
            XCTAssertEqual(found, SyntheticShelf.booksInSeries007)
            XCTAssertEqual(groups, SyntheticShelf.seriesCount)
        }
    }

    func testThousandBookShelfColdRenderMetrics() {
        let environment = ShelfEnvironment()
        environment.library.books = SyntheticShelf.books()
        measure(metrics: metrics, options: manualOptions) {
            let cache = BookshelfQueryCache()
            let window = makePerformanceWindow()
            startMeasuring()
            let host = UIHostingController(rootView: environment.root(BookshelfView(
                onOpenBook: { _, _ in }, searchText: "シリーズ", debouncedSearchText: "シリーズ", queryCache: cache,
            )))
            window.rootViewController = host
            window.isHidden = false
            window.layoutIfNeeded()
            stopMeasuring()
            XCTAssertEqual(cache.cachedBooks?.count, SyntheticShelf.bookCount, "The view ran the query over every book")
            window.isHidden = true
            window.rootViewController = nil
            // Let UIKit release the previous iteration's hierarchy, so peaks do not pile up.
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        }
    }

    func testThousandBookShelfScrollAndQueryUpdatesMainThreadStalls() async throws {
        let environment = ShelfEnvironment()
        let library = environment.library
        library.books = SyntheticShelf.books()
        let cache = BookshelfQueryCache()
        let window = makePerformanceWindow()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let memoryBefore = footprintMegabytes()

        // Cold host with the search bar visible: every book matches the shared series prefix.
        let renderProbe = MainStallProbe()
        renderProbe.start()
        let started = ContinuousClock.now
        let host = UIHostingController(rootView: environment.root(BookshelfView(
            onOpenBook: { _, _ in }, searchText: "シリーズ", debouncedSearchText: "シリーズ", queryCache: cache,
        )))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let coldRender = milliseconds(ContinuousClock.now - started)
        try await Task.sleep(for: .milliseconds(300))
        renderProbe.stop()
        XCTAssertEqual(cache.cachedBooks?.count, SyntheticShelf.bookCount)

        // Scroll through the shelf.
        let scroll = try XCTUnwrap(host.view.allSubviews(of: UIScrollView.self)
            .max { $0.contentSize.height < $1.contentSize.height })
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height * 3, "A long shelf to scroll")
        let scrollProbe = MainStallProbe()
        scrollProbe.start()
        var offset = 0.0
        var steps = 0
        while steps < 60, offset < scroll.contentSize.height - scroll.bounds.height {
            offset += scroll.bounds.height * 0.6
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await Task.sleep(for: .milliseconds(20))
            steps += 1
        }
        try await Task.sleep(for: .milliseconds(100))
        scrollProbe.stop()
        XCTAssertGreaterThan(scroll.contentOffset.y, scroll.bounds.height * 2)

        // Live query updates typed into the real search field (includes the 150 ms debounce).
        scroll.setContentOffset(.zero, animated: false)
        try await waitUntil("search field") { !host.view.allSubviews(of: UITextField.self).isEmpty }
        let field = try XCTUnwrap(host.view.allSubviews(of: UITextField.self).first)
        XCTAssertTrue(field.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        let queryProbe = MainStallProbe()
        queryProbe.start()
        var updateLatency: [Double] = []
        for _ in 0 ..< 3 {
            for (edit, expected) in [("007", SyntheticShelf.booksInSeries007), ("", SyntheticShelf.bookCount)] {
                let begin = DispatchTime.now().uptimeNanoseconds
                if edit.isEmpty {
                    for _ in 0 ..< 3 { field.deleteBackward() }
                } else {
                    field.insertText(edit)
                }
                try await waitUntil("\(expected) matches") { cache.cachedBooks?.count == expected }
                updateLatency.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000)
            }
        }
        field.resignFirstResponder()
        try await Task.sleep(for: .milliseconds(100))
        queryProbe.stop()

        // Catalog updates while the shelf is on screen.
        let updateProbe = MainStallProbe()
        updateProbe.start()
        let revision = library.catalog.revision
        for index in 0 ..< 10 {
            library.toggleFavorite(bookId: String(format: "synthetic-%04d", index * 3 + 1))
            try await Task.sleep(for: .milliseconds(30))
        }
        await library.waitForDerivedCaches()
        try await Task.sleep(for: .milliseconds(100))
        updateProbe.stop()
        XCTAssertGreaterThan(library.catalog.revision, revision)

        reportTelemetry("shelf.hosted", [
            ("cold_render_ms", coldRender), ("search_update_median_ms", median(updateLatency)),
            ("search_update_max_ms", updateLatency.max() ?? 0), ("scroll_steps", Double(steps)),
            ("footprint_delta_mb", footprintMegabytes() - memoryBefore), ("footprint_mb", footprintMegabytes()),
        ])
        XCTAssertLessThan(updateLatency.max() ?? .infinity, ShelfBudget.liveSearch, "live search")
        for (phase, probe, budget) in [
            ("cold_render", renderProbe, ShelfBudget.firstRenderStall),
            ("scroll", scrollProbe, ShelfBudget.interactionStall),
            ("search", queryProbe, ShelfBudget.interactionStall),
            ("favorite", updateProbe, ShelfBudget.interactionStall),
        ] {
            reportTelemetry("shelf.stall.\(phase)", [
                ("max_gap_ms", probe.maxGapMilliseconds), ("over_100ms", Double(probe.stallsOver100)),
                ("samples", Double(probe.samples)),
            ])
            XCTAssertGreaterThan(probe.samples, 5, "\(phase): the probe must have run")
            XCTAssertLessThan(probe.maxGapMilliseconds, budget, "\(phase): main-thread stall")
        }
    }
}
