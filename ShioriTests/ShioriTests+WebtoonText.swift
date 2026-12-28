@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

@MainActor
extension ShioriTests {
    func testInlineWebtoonWaitsForRequestedChapterAndReflow() {
        let position = WebtoonTextPosition()
        let store = TextProgressStore()
        store.setProgress(0.4, forPage: 7)
        let layout = WebtoonTextPosition.Layout(
            style: TextReadingStyle(vertical: false), viewport: CGSize(width: 390, height: 800), pageCount: 9,
        )
        func sample(_ index: Int, top: CGFloat, height: CGFloat = 2800) -> WebtoonTextPosition.Action {
            position.update(
                frames: [index: CGRect(x: 0, y: top, width: 390, height: height)],
                layout: layout, page: 7, textPages: [0, 7, 8], store: store,
            )
        }

        XCTAssertEqual(sample(0, top: 0), .scroll(.top))
        XCTAssertEqual(sample(0, top: -100), .none)
        XCTAssertNil(store.progress(forPage: 0))
        XCTAssertEqual(sample(7, top: 0), .scroll(UnitPoint(x: 0.5, y: 0.4)))
        XCTAssertEqual(sample(7, top: 0), .none)
        XCTAssertEqual(sample(7, top: -800, height: 3800), .scroll(UnitPoint(x: 0.5, y: 0.4)))
        XCTAssertEqual(sample(7, top: -1200, height: 3800), .none)
        XCTAssertEqual(store.progress(forPage: 7), 0.4)
        XCTAssertEqual(sample(7, top: -1500, height: 3800), .none)
        XCTAssertEqual(store.progress(forPage: 7), 0.5)
        XCTAssertEqual(sample(7, top: -3100, height: 3800), .none)
        XCTAssertEqual(store.progress(forPage: 7), 1)
        XCTAssertEqual(sample(8, top: -200), .visible(8))
        XCTAssertEqual(store.progress(forPage: 8), 0.1)
        XCTAssertFalse(position.jump(to: 8), "A reported page change must never trigger a scroll back to its top")
        XCTAssertTrue(position.jump(to: 7))
        XCTAssertEqual(sample(7, top: 0), .none)
        XCTAssertEqual(sample(7, top: -20), .none)
        XCTAssertEqual(store.progress(forPage: 7), 0.01)
    }

    func testWebtoonRematerializesChapterWhenWritingModeLeavesNoVisibleFrames() {
        let position = WebtoonTextPosition()
        let store = TextProgressStore()
        store.setProgress(0.62, forPage: 2)
        func sample(vertical: Bool, frames: [Int: CGRect]) -> WebtoonTextPosition.Action {
            position.update(
                frames: frames,
                layout: .init(style: .init(vertical: vertical), viewport: CGSize(width: 800, height: 390), pageCount: 3),
                page: 2, textPages: [2], store: store,
            )
        }

        XCTAssertEqual(sample(vertical: false, frames: [:]), .none)
        XCTAssertEqual(sample(vertical: false, frames: [2: CGRect(x: 0, y: -3906, width: 800, height: 6690)]), .none)
        XCTAssertEqual(sample(vertical: true, frames: [:]), .scroll(.top))
        XCTAssertEqual(sample(vertical: true, frames: [:]), .none)
        XCTAssertEqual(sample(vertical: true, frames: [2: CGRect(x: 0, y: 0, width: 800, height: 390)]), .none)
        XCTAssertEqual(store.progress(forPage: 2), 0.62)
    }

    func testWebtoonShortFinalChapterAtBookBottom() {
        let position = WebtoonTextPosition()
        let layout = WebtoonTextPosition.Layout(
            style: .init(vertical: false), viewport: CGSize(width: 390, height: 800), pageCount: 2,
        )
        func sample(_ page: Int, offset: CGFloat, firstHeight: CGFloat = 1200) -> WebtoonTextPosition.Action {
            position.update(
                frames: [
                    0: CGRect(x: 0, y: -offset, width: 390, height: firstHeight),
                    1: CGRect(x: 0, y: firstHeight - offset, width: 390, height: 200),
                ],
                layout: layout, page: page, textPages: [0, 1], store: nil,
            )
        }

        XCTAssertEqual(sample(0, offset: 0), .none)
        XCTAssertEqual(sample(0, offset: 590), .none)
        XCTAssertEqual(sample(0, offset: 600), .visible(1))
        XCTAssertEqual(sample(1, offset: 605), .none)
        XCTAssertEqual(sample(1, offset: 590), .visible(0))
        XCTAssertTrue(position.jump(to: 1))
        XCTAssertEqual(sample(1, offset: 600), .none)
        XCTAssertEqual(sample(1, offset: 600.5), .none)

        XCTAssertTrue(position.jump(to: 0))
        XCTAssertEqual(sample(0, offset: 0, firstHeight: 600), .none)
        XCTAssertEqual(sample(0, offset: 0, firstHeight: 600), .none)
        XCTAssertEqual(sample(0, offset: 5, firstHeight: 600), .none)
        XCTAssertEqual(sample(0, offset: 0, firstHeight: 500), .none)
        XCTAssertEqual(sample(0, offset: 0, firstHeight: 500), .none)
    }

    func testWebtoonShortChaptersImagesAndVerticalTextLeaveProgressAlone() {
        let position = WebtoonTextPosition()
        let store = TextProgressStore()
        store.setProgress(0.65, forPage: 0)
        for vertical in [false, true] {
            let layout = WebtoonTextPosition.Layout(
                style: TextReadingStyle(vertical: vertical), viewport: CGSize(width: 390, height: 800), pageCount: 2,
            )
            for top in [0, -10] {
                _ = position.update(
                    frames: [0: CGRect(x: 0, y: top, width: 390, height: vertical ? 1000 : 420)],
                    layout: layout, page: 0, textPages: [0], store: store,
                )
            }
            XCTAssertEqual(store.progress(forPage: 0), 0.65)
            _ = position.update(
                frames: [1: CGRect(x: 0, y: -500, width: 390, height: 1800)],
                layout: layout, page: 0, textPages: [0], store: store,
            )
            XCTAssertNil(store.progress(forPage: 1))
        }
    }

    func testWebtoonHeightOnlyResizeAndInterruptedRestore() {
        let position = WebtoonTextPosition()
        let store = TextProgressStore()
        store.setProgress(0.5, forPage: 2)
        func sample(height: CGFloat, top: CGFloat) -> WebtoonTextPosition.Action {
            position.update(
                frames: [2: CGRect(x: 0, y: top, width: 390, height: 2800)],
                layout: .init(style: .init(vertical: false), viewport: CGSize(width: 390, height: height), pageCount: 3),
                page: 2, textPages: [2], store: store,
            )
        }
        XCTAssertEqual(sample(height: 800, top: -1000), .none)
        XCTAssertEqual(sample(height: 400, top: -1000), .scroll(.center))
        XCTAssertEqual(sample(height: 400, top: -1050), .none)
        XCTAssertEqual(store.progress(forPage: 2), 0.5)
        position.cancelRestore()
        XCTAssertEqual(sample(height: 400, top: -600), .none)
        XCTAssertEqual(store.progress(forPage: 2), 0.25)
    }

    func testWebtoonRepeatsADroppedRestoreCommandABoundedNumberOfTimes() {
        let position = WebtoonTextPosition()
        let store = TextProgressStore()
        store.setProgress(0.5, forPage: 2)
        func sample(height: CGFloat, top: CGFloat) -> WebtoonTextPosition.Action {
            position.update(
                frames: [2: CGRect(x: 0, y: top, width: 390, height: 2800)],
                layout: .init(style: .init(vertical: false), viewport: CGSize(width: 390, height: height), pageCount: 3),
                page: 2, textPages: [2], store: store,
            )
        }
        XCTAssertNil(position.retryRestore(), "Nothing to restore yet")
        XCTAssertEqual(sample(height: 800, top: -1000), .none)
        XCTAssertEqual(sample(height: 400, top: -1000), .scroll(.center))
        for attempt in 1 ... 3 {
            let retry = position.retryRestore()
            XCTAssertEqual(retry?.page, 2, "attempt \(attempt)")
            XCTAssertEqual(retry?.anchor, .center, "attempt \(attempt)")
        }
        XCTAssertNil(position.retryRestore(), "Gives up instead of fighting the scroll view forever")
        XCTAssertEqual(store.progress(forPage: 2), 0.5)

        XCTAssertEqual(sample(height: 500, top: -1000), .scroll(.center))
        XCTAssertNotNil(position.retryRestore(), "A new layout starts over")
        position.cancelRestore()
        XCTAssertNil(position.retryRestore(), "A drag wins over the restore")

        XCTAssertEqual(sample(height: 300, top: -1000), .scroll(.center))
        XCTAssertEqual(sample(height: 300, top: -1250), .none)
        XCTAssertNil(position.retryRestore(), "A landed restore is not repeated")
    }

    func testWebtoonResumesTrackingOnceARestoreRunsOutOfRetries() {
        let position = WebtoonTextPosition()
        let store = TextProgressStore()
        store.setProgress(0.5, forPage: 2)
        func sample(height: CGFloat, top: CGFloat) -> WebtoonTextPosition.Action {
            position.update(
                frames: [2: CGRect(x: 0, y: top, width: 390, height: 2800)],
                layout: .init(style: .init(vertical: false), viewport: CGSize(width: 390, height: height), pageCount: 4),
                page: 2, textPages: [2], store: store,
            )
        }
        XCTAssertEqual(sample(height: 800, top: -1000), .none)
        XCTAssertEqual(sample(height: 400, top: -1000), .scroll(.center))
        for _ in 1 ... 3 {
            XCTAssertNotNil(position.retryRestore())
        }
        XCTAssertNil(position.retryRestore())
        XCTAssertFalse(position.hasUserScrolled)
        XCTAssertEqual(store.progress(forPage: 2), 0.5, "Giving up alone records nothing")

        // Trackpad or accessibility scrolling: the frames move without a drag cancelling the restore.
        XCTAssertEqual(sample(height: 400, top: -600), .none)
        XCTAssertTrue(position.hasUserScrolled)
        XCTAssertTrue(position.didChangeTextProgress)
        XCTAssertEqual(store.progress(forPage: 2), 0.25)

        // A later jump gets its own retry budget.
        XCTAssertTrue(position.jump(to: 1))
        XCTAssertTrue(position.jump(to: 2))
        XCTAssertNotNil(position.retryRestore())
    }

    func testWebtoonHostRestoresInlineProgressAcrossReflowAndWritingModes() async throws {
        let body = String(repeating: "<p>一つの章が何画面にも続く文章です。次の行まで読み進めます。</p>", count: 80)
        let chapter = TextEPUBFixture.xhtml(title: "Book", body: body)
        let url = try TextEPUBFixture.write(files: ["OEBPS/ch.xhtml": Data(chapter.utf8)], spine: ["ch.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try EPUBParser.open(url: url)
        let store = TextProgressStore()
        store.setProgress(0.4, forPage: 0)
        var reader = WebtoonReaderView(
            document: document, currentPage: .constant(0), marginCropEnabled: false,
            colorAdjustment: .init(), darkBackground: false, textStyle: .init(vertical: false),
            textProgressStore: store, onToggleHUD: {},
        )
        let host = UIHostingController(rootView: reader)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        let previousPixelLimit = EPUBDocument.defaultPageMaxPixelDimension
        window.addSubview(host.view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.isHidden = false
        defer {
            host.view.removeFromSuperview()
            window.isHidden = true
            EPUBDocument.defaultPageMaxPixelDimension = previousPixelLimit
        }

        func atProgress(_ value: Double, height: CGFloat = 800) -> Bool {
            let scrolls = host.view.descendants(of: UIScrollView.self)
            guard scrolls.count == 1, let scroll = scrolls.first, scroll.bounds.height == height else { return false }
            let span = scroll.contentSize.height - height
            return span > height && abs(scroll.contentOffset.y / span - value) < 0.005
        }

        guard await waitForWebtoon("saved paged position", until: { atProgress(0.4) }) else { return }
        let scroll = try XCTUnwrap(host.view.descendants(of: UIScrollView.self).first)
        let initialHeight = scroll.contentSize.height
        scroll.setContentOffset(CGPoint(x: 0, y: (initialHeight - scroll.bounds.height) * 0.62), animated: false)
        guard await waitForWebtoon("inline scroll recorded", until: {
            abs((store.progress(forPage: 0) ?? 0) - 0.62) < 0.005
        }) else { return }

        reader.textStyle = .init(vertical: false, font: .gothic, size: 26)
        host.rootView = reader
        guard await waitForWebtoon("font reflow", until: {
            scroll.contentSize.height > initialHeight && atProgress(0.62)
        }) else { return }

        host.view.frame.size = CGSize(width: 800, height: 390)
        guard await waitForWebtoon("rotation", until: { atProgress(0.62, height: 390) }) else { return }

        reader.textStyle.vertical = true
        host.rootView = reader
        guard await waitForWebtoon("vertical writing", until: {
            guard let chapter = host.view.descendants(of: TextChapterView.self).first else { return false }
            return abs(chapter.progress - 0.62) < 0.005
        }) else { return }
        reader.textStyle.vertical = false
        host.rootView = reader
        _ = await waitForWebtoon("return to inline writing") { atProgress(0.62, height: 390) }
    }

    /// Opening a bookmark of the chapter on screen changes no page; only the request moves the feed.
    func testWebtoonHostJumpRequestMovesWithinTheChapterOnScreen() async throws {
        let body = String(repeating: "<p>一つの章が何画面にも続く文章です。次の行まで読み進めます。</p>", count: 80)
        let chapter = TextEPUBFixture.xhtml(title: "Book", body: body)
        let url = try TextEPUBFixture.write(files: ["OEBPS/ch.xhtml": Data(chapter.utf8)], spine: ["ch.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }
        let store = TextProgressStore()
        var reader = try WebtoonReaderView(
            document: EPUBParser.open(url: url), currentPage: .constant(0), marginCropEnabled: false,
            colorAdjustment: .init(), darkBackground: false, textStyle: .init(vertical: false),
            textProgressStore: store, onToggleHUD: {},
        )
        let host = UIHostingController(rootView: reader)
        let window = makePerformanceWindow(size: CGSize(width: 390, height: 800))
        let previousPixelLimit = EPUBDocument.defaultPageMaxPixelDimension
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            EPUBDocument.defaultPageMaxPixelDimension = previousPixelLimit
        }

        func feed() -> UIScrollView? {
            host.view.descendants(of: UIScrollView.self).first
        }
        func atProgress(_ value: Double) -> Bool {
            guard let scroll = feed() else { return false }
            let span = scroll.contentSize.height - scroll.bounds.height
            return span > scroll.bounds.height && abs(scroll.contentOffset.y / span - value) < 0.005
        }
        func open(_ request: ReaderJumpRequest) {
            reader.jumpRequest = request
            host.rootView = reader
        }

        guard await waitForWebtoon("chapter start", until: { atProgress(0) }) else { return }
        let bookmark = ReaderJumpRequest(pageIndex: 0, chapterProgress: 0.7)
        open(bookmark)
        guard await waitForWebtoon("bookmark", until: { atProgress(0.7) }) else { return }
        XCTAssertEqual(store.progress(forPage: 0) ?? 0, 0.7, accuracy: 0.005)

        let scroll = try XCTUnwrap(feed())
        scroll.setContentOffset(
            CGPoint(x: 0, y: (scroll.contentSize.height - scroll.bounds.height) * 0.2), animated: false,
        )
        guard await waitForWebtoon("reading on", until: {
            abs((store.progress(forPage: 0) ?? 0) - 0.2) < 0.005
        }) else { return }
        open(bookmark)
        guard await waitForWebtoon("an old request is not replayed", until: { atProgress(0.2) }) else { return }

        open(ReaderJumpRequest(pageIndex: 0, chapterProgress: 0.7))
        _ = await waitForWebtoon("the same bookmark again") { atProgress(0.7) }
    }

    func testWebtoonHostReportsFinalVerticalChapterOnlyAtItsEndingEdge() async throws {
        let chapter = TextEPUBFixture.xhtml(title: "Book", body: "<p>短い章です。</p>")
        let url = try TextEPUBFixture.write(files: [
            "OEBPS/ch1.xhtml": Data(chapter.utf8),
            "OEBPS/ch2.xhtml": Data(chapter.utf8),
        ], spine: ["ch1.xhtml", "ch2.xhtml"])
        defer { try? FileManager.default.removeItem(at: url) }
        var reported: [Int] = []
        let reader = try WebtoonReaderView(
            document: EPUBParser.open(url: url), currentPage: .constant(0), marginCropEnabled: false,
            colorAdjustment: .init(), darkBackground: false, textStyle: .init(vertical: true),
            textProgressStore: TextProgressStore(), onToggleHUD: {},
            onMaxVisiblePageChanged: { reported.append($0) },
        )
        let host = UIHostingController(rootView: reader)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        let previousPixelLimit = EPUBDocument.defaultPageMaxPixelDimension
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            EPUBDocument.defaultPageMaxPixelDimension = previousPixelLimit
        }

        func feed() -> UIScrollView? {
            host.view.descendants(of: UIScrollView.self).first
        }
        guard await waitForWebtoon("vertical feed", until: {
            guard let scroll = feed() else { return false }
            return scroll.bounds.height > 0 && scroll.contentSize.height > scroll.bounds.height * 1.5
        }) else { return }
        let scroll = try XCTUnwrap(feed())
        scroll.setContentOffset(CGPoint(x: 0, y: 100), animated: false)
        guard await waitForWebtoon("leading edge", until: { !reported.isEmpty }) else { return }
        XCTAssertEqual(reported, [0], "The next chapter is peeking in")

        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        _ = await waitForWebtoon("ending edge") { reported.last == 1 }
    }

    private func waitForWebtoon(
        _ label: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool,
    ) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        var matches = 0
        while ContinuousClock.now < deadline {
            matches = condition() ? matches + 1 : 0
            if matches == 3 {
                return true
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        XCTFail("Timed out waiting for Webtoon \(label)", file: file, line: line)
        return false
    }
}

extension UIView {
    fileprivate func descendants<T: UIView>(of type: T.Type) -> [T] {
        subviews.compactMap { $0 as? T } + subviews.flatMap { $0.descendants(of: type) }
    }
}
