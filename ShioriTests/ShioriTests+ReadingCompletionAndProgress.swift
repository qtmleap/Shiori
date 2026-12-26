@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

private let phone = CGSize(width: 390, height: 844)

private func input(
    _ currentPage: Int,
    of totalPages: Int,
    text: TextPageProgress? = nil,
    maxVisiblePage: Int? = nil,
) -> ReaderProgressEvaluationInput {
    ReaderProgressEvaluationInput(
        currentPage: currentPage,
        totalPages: totalPages,
        maxVisiblePage: maxVisiblePage ?? currentPage,
        isTextPage: text != nil,
        textEntry: text,
        isPagedMode: true,
    )
}

/// A paged reader on a one-chapter text book, outside any window so page turns complete synchronously.
@MainActor
private func makeTextReader(paragraphs: Int, store: TextProgressStore) throws -> PageCurlContainer.Coordinator {
    let body = String(repeating: "<p>吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。</p>", count: paragraphs)
    let chapter = TextEPUBFixture.xhtml(title: "Book", body: body)
    let url = try TextEPUBFixture.write(files: ["OEBPS/ch.xhtml": Data(chapter.utf8)], spine: ["ch.xhtml"])
    defer { try? FileManager.default.removeItem(at: url) }
    let container = try PageCurlContainer(
        document: EPUBParser.open(url: url),
        slots: [SpreadSlot(id: 0, pageIndices: [0])],
        slotsRevision: 0,
        currentSlotIndex: .constant(0),
        direction: .rtl,
        transitionStyle: .curl,
        darkBackground: false,
        marginCropEnabled: false,
        colorAdjustment: ColorAdjustment(),
        tapZonesEnabled: true,
        interactionMode: .iBunkoS,
        textProgressStore: store,
        onTapAction: { _ in },
    )
    return PageCurlContainer.Coordinator(parent: container)
}

@MainActor
extension ShioriTests {
    private func makeProgressStore(_ book: MangaItem) -> LibraryStore {
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(),
            downloadManager: DownloadManager(),
            inMemoryStore: true,
        )
        store.books = [book]
        return store
    }

    func testSingleChapterTextEPUBOpeningDoesNotMarkCompletedAndHUDShowsAccurateProgress() {
        let store = makeProgressStore(MangaItem(id: "text", title: "Text"))
        store.recordOpenedBookMetadata(bookId: "text", totalPages: 1, direction: .rtl, isImageBook: false)
        XCTAssertEqual(store.book(id: "text")?.isCompleted, false)
        XCTAssertNil(store.book(id: "text")?.lastReadDate)

        let start = TextPageProgress(progress: 0, isAtEnd: false)
        XCTAssertEqual(ReaderProgressEvaluator.evaluate(input(0, of: 1, text: start)).isAtEnd, false)
        XCTAssertFalse(ReaderProgressEvaluator.shouldSaveOnFlush(
            hasUnsavedChange: false, isCompleted: false, pageCount: 1, isTextPage: true, isAtEnd: false,
        ))

        func ratio(_ chapter: Double) -> Double {
            ReaderProgressEvaluator.displayedRatio(
                currentPage: 0, totalPages: 1, isTextPage: true, chapterProgress: chapter,
            )
        }
        XCTAssertEqual(ratio(0), 0)
        XCTAssertEqual(ratio(0.5), 0.5)
        XCTAssertEqual(ratio(0.999), 0.99, "Only the visible chapter end reaches 100%")
        XCTAssertEqual(ratio(1), 1)
        XCTAssertEqual(
            ReaderProgressEvaluator.displayedRatio(
                currentPage: 0, totalPages: 4, isTextPage: false, chapterProgress: 0,
            ),
            0.25,
            "Image books keep counting whole pages",
        )
    }

    func testTextEPUBChapterProgressAndIsAtEndPersistWithoutWeakControllerFallback() async throws {
        let progressStore = TextProgressStore()
        var reader: PageCurlContainer.Coordinator? = try makeTextReader(paragraphs: 120, store: progressStore)
        let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        reader?.pageViewController = pager
        reader?.updateViewport(size: phone, insets: .zero)
        reader?.reload(atSlot: 0)
        try await reader?.awaitDisplayedPagination()
        let count = try XCTUnwrap(reader?.textLayout(forSlot: 0)?.pageCount)
        XCTAssertGreaterThan(count, 2)

        reader?.step(by: 1)
        XCTAssertFalse(progressStore.isAtEnd(forPage: 0))
        XCTAssertEqual(reader?.currentTextPosition()?.isAtChapterEnd, false)
        for _ in 2 ..< count {
            reader?.step(by: 1)
        }
        XCTAssertEqual(reader?.currentTextPosition()?.isAtChapterEnd, true)

        // The controller is gone (as on disappear): the store alone still knows the position and the end.
        reader = nil
        let entry = try XCTUnwrap(progressStore.entry(forPage: 0))
        XCTAssertTrue(entry.isAtEnd)
        XCTAssertGreaterThan(entry.progress, 0)
        XCTAssertLessThan(entry.progress, 0.98, "Start of the last page: no percentage threshold involved")

        let update = ReaderProgressEvaluator.evaluate(input(0, of: 1, text: entry))
        XCTAssertEqual(update.isAtEnd, true)
        XCTAssertEqual(update.chapterProgress, entry.progress)
        let store = makeProgressStore(MangaItem(id: "text", title: "Text"))
        store.updateReadingProgress(bookId: "text", update)
        XCTAssertEqual(store.book(id: "text")?.isCompleted, true)
        XCTAssertEqual(store.readingState(for: "text").chapterProgress, entry.progress, accuracy: 0.0001)
    }

    func testSingleScreenFitsViewportTextBookCanCompleteWhenUnreadAndNoOpsWhenCompleted() async throws {
        let geometry = TextScrollGeometry(vertical: false, contentSize: phone, viewportSize: phone)
        XCTAssertTrue(geometry.fitsInViewport)

        let progressStore = TextProgressStore()
        let reader = try makeTextReader(paragraphs: 1, store: progressStore)
        reader.updateViewport(size: phone, insets: .zero)
        try await reader.awaitDisplayedPagination()
        XCTAssertTrue(progressStore.isAtEnd(forPage: 0), "Known from layout alone, without a page turn")
        XCTAssertNil(progressStore.progress(forPage: 0), "Layout never writes a position")

        func shouldSave(completed: Bool) -> Bool {
            ReaderProgressEvaluator.shouldSaveOnFlush(
                hasUnsavedChange: false, isCompleted: completed, pageCount: 1,
                isTextPage: true, isAtEnd: progressStore.isAtEnd(forPage: 0),
            )
        }
        XCTAssertTrue(shouldSave(completed: false))
        XCTAssertFalse(shouldSave(completed: true))
    }

    func testWebtoonShortFinalChapterAndMaxVisiblePageCompleteAccurately() {
        let position = WebtoonTextPosition()
        let progressStore = TextProgressStore()
        let layout = WebtoonTextPosition.Layout(
            style: .init(vertical: false), viewport: CGSize(width: 390, height: 800), pageCount: 2,
        )
        func scroll(to offset: CGFloat) {
            _ = position.update(
                frames: [
                    0: CGRect(x: 0, y: -offset, width: 390, height: 1200),
                    1: CGRect(x: 0, y: 1200 - offset, width: 390, height: 200),
                ],
                layout: layout, page: 0, textPages: [0, 1], store: progressStore,
            )
        }

        scroll(to: 0)
        XCTAssertFalse(position.hasUserScrolled, "The first sample is layout, not reading")
        XCTAssertNil(position.takeMaxVisiblePageChange())
        scroll(to: 450)
        XCTAssertTrue(position.hasUserScrolled)
        XCTAssertEqual(position.takeMaxVisiblePageChange(), 1)
        XCTAssertNil(position.takeMaxVisiblePageChange(), "Reported once")
        XCTAssertFalse(progressStore.isAtEnd(forPage: 1), "Partly visible is not the end")

        scroll(to: 600)
        XCTAssertTrue(progressStore.isAtEnd(forPage: 1))
        XCTAssertTrue(position.didChangeTextProgress)
        XCTAssertNil(progressStore.progress(forPage: 1))
        scroll(to: 601)
        XCTAssertFalse(position.didChangeTextProgress)

        // The top-anchored page is still 0, yet the final chapter has been seen to its end.
        var evaluation = input(
            0, of: 2,
            text: TextPageProgress(progress: 0.9, isAtEnd: false),
            maxVisiblePage: position.maxVisiblePage,
        )
        evaluation.isFinalPageText = true
        evaluation.finalPageEntry = progressStore.entry(forPage: 1)
        XCTAssertEqual(ReaderProgressEvaluator.evaluate(evaluation).isAtEnd, true)
        evaluation.finalPageEntry = TextPageProgress(progress: 0.1, isAtEnd: false)
        XCTAssertEqual(ReaderProgressEvaluator.evaluate(evaluation).isAtEnd, false)
    }

    func testPagedMangaFinalSpreadMarksCompletedAndStickyCompletionSurvivesBackTurn() throws {
        let slots = SpreadLayoutEngine.buildSlots(
            pageCount: 5, isDoublePage: true, singleCoverPage: true, spreadShift: false,
        )
        let final = try XCTUnwrap(slots.last)
        XCTAssertEqual(final.pageIndices, [3, 4])

        let store = makeProgressStore(MangaItem(id: "manga", title: "Manga"))
        let update = ReaderProgressEvaluator.evaluate(
            input(final.primaryPageIndex, of: 5, maxVisiblePage: final.lastPageIndex),
        )
        XCTAssertEqual(update.isAtEnd, true)
        store.updateReadingProgress(bookId: "manga", update)
        XCTAssertEqual(store.book(id: "manga")?.isCompleted, true)

        let back = ReaderProgressEvaluator.evaluate(input(1, of: 5, maxVisiblePage: 2))
        XCTAssertEqual(back.isAtEnd, false)
        store.updateReadingProgress(bookId: "manga", back)
        XCTAssertEqual(store.book(id: "manga")?.currentPage, 1)
        XCTAssertEqual(store.book(id: "manga")?.isCompleted, true)
    }

    func testOpeningCompletedBookAndFlushingWithoutUserNavigationEmitsZeroWrites() {
        let readAt = Date(timeIntervalSince1970: 1000)
        let book = MangaItem(
            id: "done", title: "Done", currentPage: 0, totalPages: 1, isCompleted: true, lastReadDate: readAt,
        )
        let store = makeProgressStore(book)
        store.recordOpenedBookMetadata(bookId: "done", totalPages: 1, direction: .rtl, isImageBook: true)

        XCTAssertFalse(ReaderProgressEvaluator.shouldSaveOnFlush(
            hasUnsavedChange: false, isCompleted: true, pageCount: 1, isTextPage: false, isAtEnd: false,
        ))
        XCTAssertEqual(store.book(id: "done")?.isCompleted, true)
        XCTAssertEqual(store.book(id: "done")?.lastReadDate, readAt)
        XCTAssertTrue(store.history.isEmpty)
    }

    func testMixedEPUBWithImageCoverKeepsChapterPositionOnReopen() throws {
        let cover = TextEPUBFixture.xhtml(title: "Cover", body: #"<img src="images/cover.png" alt="Cover"/>"#)
        let chapter = TextEPUBFixture.xhtml(title: "Book", body: "<p>吾輩は猫である。名前はまだ無い。</p>")
        let url = try TextEPUBFixture.write(files: [
            "OEBPS/cover.xhtml": Data(cover.utf8),
            "OEBPS/ch.xhtml": Data(chapter.utf8),
            "OEBPS/images/cover.png": TextEPUBFixture.pngData(),
        ], spine: ["cover.xhtml", "ch.xhtml"], coverImage: "images/cover.png")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try EPUBParser.open(url: url)
        XCTAssertTrue(document.isImageBasedManga, "Any image page sets this, even in a novel")
        XCTAssertEqual(document.textPageIndices(), [1])

        let store = makeProgressStore(MangaItem(id: "mixed", title: "Mixed"))
        func open(_ textStore: TextProgressStore) throws -> (startPage: Int, state: BookReadingState) {
            try ReaderResume.prepare(
                book: XCTUnwrap(store.book(id: "mixed")), document: document, initialPage: nil,
                libraryStore: store, textProgressStore: textStore,
            )
        }
        XCTAssertEqual(try open(TextProgressStore()).startPage, 0)
        let position = TextPageProgress(progress: 0.6, isAtEnd: false)
        store.updateReadingProgress(bookId: "mixed", ReaderProgressEvaluator.evaluate(input(1, of: 2, text: position)))

        let textStore = TextProgressStore()
        let resumed = try open(textStore)
        XCTAssertEqual(resumed.startPage, 1)
        XCTAssertEqual(resumed.state.chapterProgress, 0.6, accuracy: 0.0001)
        XCTAssertEqual(store.readingState(for: "mixed").chapterProgress, 0.6, accuracy: 0.0001)
        XCTAssertEqual(textStore.progress(forPage: 1), 0.6)
        XCTAssertEqual(
            ReaderProgressEvaluator.displayedRatio(
                currentPage: 1, totalPages: 2, isTextPage: true,
                chapterProgress: textStore.progress(forPage: 1) ?? 0,
            ),
            0.8,
            accuracy: 0.0001,
        )
    }

    func testWebtoonVerticalFinalChapterCompletesOnlyOnceItsEndingEdgeIsVisible() {
        // The image-final book keeps counting any intersection.
        for finalIsText in [true, false] {
            let position = WebtoonTextPosition()
            let progressStore = TextProgressStore()
            // A short vertical chapter is known to be at its end from layout alone.
            progressStore.setIsAtEnd(true, forPage: 1)
            let layout = WebtoonTextPosition.Layout(
                style: .init(vertical: true), viewport: CGSize(width: 390, height: 800), pageCount: 2,
            )
            var maxVisiblePage = 0
            func isCompleted(afterScrollingTo offset: CGFloat) -> Bool? {
                _ = position.update(
                    frames: [
                        0: CGRect(x: 0, y: -offset, width: 390, height: 800),
                        1: CGRect(x: 0, y: 800 - offset, width: 390, height: 800),
                    ],
                    layout: layout, page: 0, textPages: finalIsText ? [0, 1] : [0], store: progressStore,
                )
                if let page = position.takeMaxVisiblePageChange() {
                    maxVisiblePage = max(maxVisiblePage, page)
                }
                var evaluation = input(
                    0, of: 2, text: TextPageProgress(progress: 0, isAtEnd: false), maxVisiblePage: maxVisiblePage,
                )
                evaluation.isFinalPageText = finalIsText
                evaluation.finalPageEntry = finalIsText ? progressStore.entry(forPage: 1) : nil
                return ReaderProgressEvaluator.evaluate(evaluation).isAtEnd
            }

            XCTAssertEqual(isCompleted(afterScrollingTo: 0), false)
            XCTAssertEqual(isCompleted(afterScrollingTo: 100), !finalIsText, "Only the leading edge is visible")
            XCTAssertEqual(isCompleted(afterScrollingTo: 700), !finalIsText)
            XCTAssertEqual(isCompleted(afterScrollingTo: 800), true)
        }
    }
}
