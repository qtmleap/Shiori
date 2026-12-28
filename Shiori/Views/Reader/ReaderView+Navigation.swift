import ShioriCore
import SwiftUI

/// The text page on screen in paged mode. A reflow replaces the layout, so equal page numbers can hold other text.
struct DisplayedTextPage: Equatable {
    let layout: ObjectIdentifier
    let subPageIndex: Int
}

extension ReaderView {
    // MARK: - Bookmarks

    /// Bookmark of what is on screen: of either page of a spread, or of the visible part of a text chapter.
    var activeBookmark: ShioriBookmark? {
        let isPaged = settings.layoutMode == .paged
        let pages = (isPaged ? currentSlot?.pageIndices : nil) ?? [currentPage]
        return pages.lazy.compactMap { bookmark(onVisiblePage: $0, isPaged: isPaged) }.first
    }

    private func bookmark(onVisiblePage page: Int, isPaged: Bool) -> ShioriBookmark? {
        guard let document, isTextPage(page, in: document) else {
            return readingState.bookmark(forBookId: book.id, pageIndex: page)
        }
        guard isPaged else {
            let position = displayedChapterProgress
            return readingState.bookmark(forBookId: book.id, pageIndex: page) {
                abs(($0.chapterProgress ?? 0) - position) <= 0.02
            }
        }
        // The page container is not observable; this copy changes with every page turn and reflow.
        guard displayedTextPage != nil, let match = controllerBox.controller?.activeTextPageMatch() else { return nil }
        return readingState.bookmark(forBookId: book.id, pageIndex: page) {
            match.layout.pageIndex(forProgress: $0.chapterProgress ?? 0) == match.subPageIndex
        }
    }

    /// Position a new bookmark stores for the chapter on screen; `nil` on image pages.
    var bookmarkChapterProgress: Double? {
        guard let document, isTextPage(currentPage, in: document) else { return nil }
        if settings.layoutMode == .paged, let position = controllerBox.controller?.currentTextPosition(),
           position.pageIndex == currentPage
        {
            return position.progress
        }
        return textProgressStore.progress(forPage: currentPage) ?? 0
    }

    func showBookmarkEditor() {
        guard document != nil else { return }
        flushProgressSave()
        showingBookmarkSheet = true
    }

    var bookmarkEditor: some View {
        let existing = activeBookmark
        let page = existing?.pageIndex ?? currentPage
        return BookmarkEditorSheet(
            book: book,
            pageIndex: page,
            totalPages: document?.pageCount ?? book.totalPages,
            chapterTitle: document?.chapterTitle(forPage: page),
            chapterProgress: existing == nil ? bookmarkChapterProgress : existing?.chapterProgress,
            existing: existing,
        )
        .presentationDetents([.medium, .large])
    }

    func jump(to bookmark: ShioriBookmark) {
        jump(toPage: bookmark.pageIndex, chapterProgress: bookmark.chapterProgress)
    }

    /// Opens a page at an exact position, also inside the chapter already on screen.
    func jump(toPage pageIndex: Int, chapterProgress: Double?) {
        guard let document, document.pages.indices.contains(pageIndex) else { return }
        let request = ReaderJumpRequest(pageIndex: pageIndex, chapterProgress: chapterProgress)
        // A jump leaves the previously visible pages behind.
        maxVisiblePage = pageIndex
        if settings.layoutMode == .paged {
            controllerBox.controller?.jump(request)
            return
        }
        jumpRequest = request
        guard isTextPage(pageIndex, in: document) else { return }
        // Written here as well: a jump inside the chapter changes no page, so nothing else would report it.
        textProgressStore.setProgress(chapterProgress ?? 0, forPage: pageIndex)
        if pageIndex == currentPage {
            noteUserProgress()
        }
    }

    // MARK: - Text Search

    @ViewBuilder
    var textSearchSheet: some View {
        if let document {
            TextSearchSheet(
                document: document,
                initialQuery: textSearchQuery,
                appearance: settingsStore.shelfAppearance,
            ) { match, query in
                textSearchQuery = query
                jump(toPage: match.chapterIndex, chapterProgress: match.chapterProgress)
            }
        }
    }

    // MARK: - Page Turns Without Touch

    /// Turns one page in reading order, for the keyboard and VoiceOver.
    func turnPage(by delta: Int) {
        hideHUDIfVisible()
        if settings.layoutMode == .paged {
            controllerBox.controller?.step(by: delta)
        } else {
            jumpToPage(currentPage + delta)
        }
    }

    var isShowingSheet: Bool {
        showingSettingsSheet || showingBookmarkSheet || showingThumbnailsSheet || showingTextSearch
    }

    func handleKeyCommand(_ command: ReaderKeyCommand) {
        // Text turns in its writing direction, whatever the book's page direction.
        let layoutDirection = settings.layoutMode == .paged ? controllerBox.controller?.pageDirection : nil
        if let delta = command.pageDelta(direction: layoutDirection ?? direction) {
            turnPage(by: delta)
            return
        }
        switch command {
            case .bookmark:
                showBookmarkEditor()
            case .escape where showHUD:
                hideHUDIfVisible()
            case .escape:
                closeReader()
            case .leftArrow, .rightArrow, .nextPage, .previousPage:
                break
        }
    }

    func closeReader() {
        flushProgressSave()
        dismiss()
    }

    // MARK: - Next Volume

    /// Whether the end of the book is on screen.
    var isAtBookEnd: Bool {
        guard let document, document.pageCount > 0 else { return false }
        let last = document.pageCount - 1
        if isTextPage(last, in: document) {
            return currentPage == last && displayedChapterProgress >= 1
        }
        guard settings.layoutMode == .paged else {
            // `currentPage` is the topmost page; short pages can fill the screen below it.
            return maxVisiblePage >= last && currentPage >= last - 2
        }
        return currentSlot?.lastPageIndex == last
    }

    @ViewBuilder
    var nextVolumeOverlay: some View {
        if let onOpenNextVolume, !isScrubbing, isAtBookEnd, let next = libraryStore.catalog.nextVolume(after: book) {
            ReaderNextVolumeOverlay(
                nextVolume: next,
                darkBackground: settings.backgroundBrightnessDark,
                bottomPadding: showHUD ? 136 : 44,
            ) { volume in
                flushProgressSave()
                onOpenNextVolume(volume)
            }
            .transition(.opacity)
        }
    }
}
