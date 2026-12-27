@testable import Shiori
import ShioriCore
import XCTest

@MainActor
extension ShioriTests {
    private func label(_ configure: (inout MangaItem) -> Void) -> ReadingProgressLabel {
        var book = MangaItem(id: "progress", title: "Progress")
        configure(&book)
        return ReadingProgressLabel(state: BookReadingState(book: book))
    }

    func testCompletedBooksAreCompletedEvenWithoutAPageCount() {
        let remoteOnly = label { $0.isCompleted = true; $0.totalPages = 0 }
        XCTAssertEqual(remoteOnly, .completed)
        XCTAssertEqual(remoteOnly.text, String(localized: "読了"))
        XCTAssertNil(remoteOnly.trailingPercentText)

        let local = label { $0.isCompleted = true; $0.totalPages = 10; $0.currentPage = 9 }
        XCTAssertEqual(local, .completed)
    }

    func testStartedBooksShowPageAndPercent() {
        let started = label { $0.totalPages = 200; $0.currentPage = 50; $0.lastReadDate = Date() }
        XCTAssertEqual(started, .pages(page: 51, total: 200, percent: 25))
        XCTAssertEqual(started.text, "P.51 / 200")
        XCTAssertEqual(started.trailingPercentText, "25%")
    }

    func testABookLeftOnItsFirstPageIsNotUnread() {
        let opened = label { $0.totalPages = 200; $0.lastReadDate = Date() }
        XCTAssertEqual(opened, .pages(page: 1, total: 200, percent: 0))
    }

    func testRemoteProgressWithoutAPageCountShowsOnlyThePercentage() {
        let remote = label { $0.totalPages = 0; $0.syncedProgressRatio = 0.42; $0.lastReadDate = Date() }
        XCTAssertEqual(remote, .percentOnly(42))
        XCTAssertEqual(remote.text, "42%")
        XCTAssertNil(remote.trailingPercentText, "The percentage is not repeated")
    }

    func testUntouchedBooksAreUnread() {
        XCTAssertEqual(label { $0.totalPages = 0 }, .unread)
        let known = label { $0.totalPages = 200 }
        XCTAssertEqual(known, .unread)
        XCTAssertEqual(known.text, String(localized: "未読"))
        XCTAssertNil(known.trailingPercentText)
    }
}
