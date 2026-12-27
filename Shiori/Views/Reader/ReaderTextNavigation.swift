import Foundation
import ShioriCore
import SwiftUI

/// An explicit move to a saved position. A new `id` repeats the move, so the same bookmark can be opened twice and
/// another position of the chapter on screen can be reached.
struct ReaderJumpRequest: Equatable {
    let id: UUID
    let pageIndex: Int
    let chapterProgress: Double?

    init(id: UUID = UUID(), pageIndex: Int, chapterProgress: Double? = nil) {
        self.id = id
        self.pageIndex = pageIndex
        self.chapterProgress = chapterProgress
    }
}

/// What a page-turn tap (`.nextPage` / `.previousPage`) may do given the reader's chrome state.
/// Image and text pages follow the same policy.
enum ReaderPageTurnPolicy: Equatable {
    /// Swallow the tap (the settings live-preview sheet is open).
    case ignore
    /// Only dismiss the HUD (Kindle: the HUD covers the toggle zone, so a page tap closes it first).
    case dismissHUD
    /// Turn the page (hiding the HUD if it is up).
    case turn

    static func resolve(
        showingSettingsSheet: Bool,
        showHUD: Bool,
        interactionMode: ReaderInteractionMode,
    ) -> ReaderPageTurnPolicy {
        if showingSettingsSheet {
            return .ignore
        }
        if showHUD, interactionMode == .kindle {
            return .dismissHUD
        }
        return .turn
    }
}

/// Outcome of asking a text chapter to scroll one screenful.
enum TextPageTurnResult: Equatable {
    /// Scrolled inside the chapter.
    case scrolled
    /// Already at that end of the chapter: the caller may move to the neighbouring slot.
    case atBoundary
    /// Still loading / laying out: the tap is consumed so it never skips a whole chapter.
    case notReady
}

extension TextReadingStyle {
    /// Vertical writing turns pages right to left, horizontal writing left to right.
    var pageDirection: ReadingDirection {
        vertical ? .rtl : .ltr
    }
}

/// Where an opened book resumes.
@MainActor
enum ReaderResume {
    /// Records the metadata learnt by opening the book, then seeds the saved in-chapter position. Opening is not
    /// reading: nothing is completed, dated or pushed here.
    static func prepare(
        book: MangaItem,
        document: EPUBDocument,
        initialPage: Int?,
        libraryStore: LibraryStore,
        textProgressStore: TextProgressStore,
        initialChapterProgress: Double? = nil,
    ) -> (startPage: Int, state: BookReadingState) {
        let textPages = document.textPageIndices()
        // Resolves a synced position now that the page count is known. An image cover or illustration must not
        // wipe the chapter position of a book with text, so only books without any text page are image books here.
        libraryStore.recordOpenedBookMetadata(
            bookId: book.id,
            totalPages: document.pageCount,
            direction: document.metadata.pageProgressionDirection,
            isImageBook: !document.hasTextPages,
        )
        let state = libraryStore.readingState.state(for: libraryStore.live(book))
        let startPage = min(max(initialPage ?? state.currentPage, 0), max(0, document.pageCount - 1))
        if let initialChapterProgress, textPages.contains(startPage) {
            // Opened at a saved position (a bookmark): it wins over where reading stopped.
            textProgressStore.seedProgress(initialChapterProgress, forPage: startPage)
        } else if startPage == state.currentPage, state.chapterProgress > 0, textPages.contains(startPage) {
            textProgressStore.seedProgress(state.chapterProgress, isAtEnd: state.isCompleted, forPage: startPage)
        }
        return (startPage, state)
    }
}

/// Everything the reader knows about its position at save time.
struct ReaderProgressEvaluationInput: Equatable {
    var currentPage: Int
    var totalPages: Int
    /// Highest page on screen (second page of a spread, a page below the current one in Webtoon).
    var maxVisiblePage: Int
    var isTextPage: Bool
    /// Stored state of the current text page.
    var textEntry: TextPageProgress?
    /// Live state of the paged reader, when it is still around.
    var textSnapshot: TextPositionSnapshot?
    var isPagedMode: Bool
    /// The book's final page, judged when it is on screen below the current one.
    var isFinalPageText = false
    var finalPageEntry: TextPageProgress?
}

/// Pure progress / completion decisions of the reader.
enum ReaderProgressEvaluator {
    static func evaluate(_ input: ReaderProgressEvaluationInput) -> ReadingProgressUpdate {
        let position = textPosition(input)
        let reached = max(input.currentPage, input.maxVisiblePage)
        let judgesCurrent = input.currentPage >= input.totalPages - 1
        let endEntry = judgesCurrent ? position : input.finalPageEntry
        return ReadingProgressUpdate(
            currentPage: input.currentPage,
            totalPages: input.totalPages,
            chapterProgress: position?.progress ?? 0,
            maxVisiblePage: reached,
            isAtEnd: ReadingProgressMath.isCompleted(
                resumePage: input.currentPage,
                maxVisiblePage: reached,
                totalPages: input.totalPages,
                isTextPage: judgesCurrent ? input.isTextPage : input.isFinalPageText,
                isAtTextChapterEnd: endEntry?.isAtEnd ?? false,
            ),
        )
    }

    /// Whether closing (or backgrounding) the reader must save. Without a page turn or scroll only a one-page book
    /// that has been seen to its end still needs to be completed.
    static func shouldSaveOnFlush(
        hasUnsavedChange: Bool,
        isCompleted: Bool,
        pageCount: Int,
        isTextPage: Bool,
        isAtEnd: Bool,
    ) -> Bool {
        if hasUnsavedChange {
            return true
        }
        return !isCompleted && pageCount == 1 && (!isTextPage || isAtEnd)
    }

    /// Ratio shown by the HUD. Text chapters count the position inside them and reach 1 only at the very end.
    /// Pass `chapterProgress == 1` when the chapter end is on screen.
    static func displayedRatio(currentPage: Int, totalPages: Int, isTextPage: Bool, chapterProgress: Double) -> Double {
        guard totalPages > 0 else { return 0 }
        guard isTextPage else { return min(Double(currentPage + 1) / Double(totalPages), 1) }
        let chapter = min(max(chapterProgress, 0), 1)
        if currentPage >= totalPages - 1, chapter >= 1 {
            return 1
        }
        return min((Double(currentPage) + chapter) / Double(totalPages), 0.99)
    }

    private static func textPosition(_ input: ReaderProgressEvaluationInput) -> TextPageProgress? {
        guard input.isTextPage else { return nil }
        if input.isPagedMode, let snapshot = input.textSnapshot, snapshot.pageIndex == input.currentPage {
            return TextPageProgress(progress: snapshot.progress, isAtEnd: snapshot.isAtChapterEnd)
        }
        return input.textEntry
    }
}

/// Value types of `WebtoonTextPosition`.
extension WebtoonTextPosition {
    struct Layout: Equatable {
        let style: TextReadingStyle
        let viewport: CGSize
        let pageCount: Int
        var options: TextLayoutOptions = .init()
    }

    enum Action: Equatable {
        case scroll(UnitPoint)
        case visible(Int)
        case none
    }

    /// One measurement of the feed.
    struct Reading {
        let frames: [Int: CGRect]
        let layout: Layout
        let textPages: Set<Int>
        let store: TextProgressStore?

        var height: CGFloat {
            layout.viewport.height
        }

        var last: Int {
            layout.pageCount - 1
        }

        /// A vertical chapter fills its own screen-high cell and can be at its end as soon as it is laid out, so
        /// the final one only counts as reached once the cell's ending edge is on screen.
        func awaitsEndingEdge(_ index: Int) -> Bool {
            guard layout.style.vertical, index == last, textPages.contains(index), let frame = frames[index]
            else { return false }
            return !showsEndingEdge(frame)
        }

        func showsEndingEdge(_ frame: CGRect) -> Bool {
            frame.maxY <= height + 1 && frame.maxY > 0
        }

        /// A horizontal text chapter flowing inline in the feed.
        func isInlineText(_ index: Int) -> Bool {
            !layout.style.vertical && textPages.contains(index)
        }
    }
}
