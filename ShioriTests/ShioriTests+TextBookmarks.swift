@testable import Shiori
import ShioriCore
import UIKit
import XCTest

/// A text chapter is one book page, so its bookmarks are told apart by their position inside it.
@MainActor
final class TextBookmarkTests: XCTestCase {
    func testEveryPageMatchesExactlyItsOwnBookmarkAlsoAfterAReflow() async throws {
        let reader = try await PagedReaderHarness()
        let coordinator: PageCurlContainer.Coordinator = reader.coordinator
        let library = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(), inMemoryStore: true,
        )
        let book = MangaItem(id: "bookmarks", title: "Bookmarks")
        library.books = [book]

        // What the editor stores for the page on screen.
        let count = reader.pageCount(ofSlot: 1)
        XCTAssertGreaterThan(count, 3)
        var positions: [Double] = []
        for _ in 0 ..< count {
            coordinator.step(by: 1)
            let position = try XCTUnwrap(coordinator.currentTextPosition()).progress
            positions.append(position)
            library.upsertBookmark(
                book: book, pageIndex: 1, totalPages: 3, chapterTitle: nil, chapterProgress: position,
                note: "", ribbonColor: .crimson,
            )
        }
        XCTAssertEqual(library.bookmarks(for: book.id).compactMap(\.chapterProgress).sorted(), positions)

        // The bookmarks `ReaderView` considers to be on page `index` of `layout`.
        func marks(on index: Int, of layout: TextChapterLayout) -> [Double] {
            library.bookmarks(for: book.id)
                .compactMap(\.chapterProgress)
                .filter { layout.pageIndex(forProgress: $0) == index }
                .sorted()
        }

        let layout = try XCTUnwrap(coordinator.textLayout(forSlot: 1))
        for index in 0 ..< count {
            XCTAssertEqual(marks(on: index, of: layout), [positions[index]], "page \(index)")
        }

        coordinator.parent.textStyle = TextReadingStyle(vertical: false, size: 26)
        coordinator.reflowTextIfNeeded()
        try await coordinator.awaitDisplayedPagination()
        let reflowed = try XCTUnwrap(coordinator.textLayout(forSlot: 1))
        XCTAssertEqual((0 ..< reflowed.pageCount).flatMap { marks(on: $0, of: reflowed) }, positions)
        for position in positions {
            coordinator.jump(ReaderJumpRequest(pageIndex: 1, chapterProgress: position))
            XCTAssertTrue(marks(on: reader.page.subPageIndex, of: reflowed).contains(position))
        }
    }

    /// Through the real `ReaderView`: its bookmark button edits the mark of the page on screen only.
    func testReaderFindsATextBookmarkOnItsOwnPageOnly() async throws {
        let paragraphs = String(repeating: "<p>吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。</p>", count: 120)
        let journey = try ReaderJourney(textChapter: paragraphs)
        defer { journey.tearDown() }
        let coordinator = try await journey.open()
        try await coordinator.awaitDisplayedPagination()
        // The title tells whether an existing mark is being edited. The remove row does not: on iOS 26 it is below the
        // medium detent and not built until scrolled to.
        let editing = String(localized: "しおりを編集")
        let adding = String(localized: "しおりを挟む")
        var editorTitle: String? {
            journey.reader?.presentedViewController?.view.allSubviews(of: UINavigationBar.self).first?.topItem?.title
        }

        func turn(to subPage: Int) async throws {
            try journey.tap(.nextPage)
            try await waitUntil("text page \(subPage)") {
                coordinator.displayedPage.subPageIndex == subPage && !coordinator.isTransitioning
            }
        }
        func openEditor() async throws {
            try await journey.press(String(localized: "しおり"))
            try await waitUntil("bookmark editor") {
                journey.hasButton(String(localized: "保存")) && editorTitle != nil
            }
        }
        func closeEditor(_ button: String) async throws {
            try await journey.press(button)
            try await waitUntil("editor dismissal") { journey.reader?.presentedViewController == nil }
        }

        try await turn(to: 1)
        try await turn(to: 2)
        try journey.tap(.toggleHUD)
        try await openEditor()
        XCTAssertEqual(editorTitle, adding)
        try await closeEditor(String(localized: "保存"))

        let layout = try XCTUnwrap(coordinator.textLayout(forSlot: 0))
        let marks = journey.library.bookmarks(for: journey.book.id)
        XCTAssertEqual(marks.compactMap(\.chapterProgress), [layout.progress(forPageIndex: 2)])

        try await openEditor()
        XCTAssertEqual(editorTitle, editing, "The page's own bookmark is being edited")
        try await closeEditor(String(localized: "キャンセル"))

        try await turn(to: 3)
        try journey.tap(.toggleHUD)
        try await openEditor()
        XCTAssertEqual(editorTitle, adding, "The neighbouring page has no bookmark")
        try await closeEditor(String(localized: "キャンセル"))
    }
}
