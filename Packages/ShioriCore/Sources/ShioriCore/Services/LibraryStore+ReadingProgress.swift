import Foundation

extension LibraryStore {
    // MARK: - Reading Progress

    public func updateReadingProgress(
        bookId: String,
        currentPage: Int,
        totalPages: Int,
        recordHistory: Bool = true,
    ) {
        let clampedPage = max(0, min(currentPage, max(0, totalPages - 1)))
        let completed = totalPages > 0 && clampedPage >= totalPages - 1
        let now = Date()
        guard let result = catalog.update(id: bookId, { book in
            book.currentPage = clampedPage
            if totalPages > 0 { book.totalPages = totalPages }
            book.isCompleted = completed
            book.lastReadDate = now
        }) else { return }
        let updated = result.book

        // Page turns inside the active book are silent; a status flip, or switching to another book
        // (series "latest activity" ordering), refreshes derived groupings once.
        var impact = result.impact
        if lastActiveBookId != bookId {
            lastActiveBookId = bookId
            impact = max(impact, .derived)
        }
        catalog.publish(impact)

        readingState.state(for: updated).apply(updated)
        readingState.noteReadingActivity(bookId: bookId, isCompleted: completed, hasLastRead: true)

        var entry: ReadingHistoryEntry?
        if recordHistory {
            let created = ReadingHistoryEntry(
                bookId: bookId,
                bookTitle: updated.title,
                pageIndex: clampedPage,
                totalPages: totalPages,
                readAt: now,
            )
            readingState.recordHistory(created)
            entry = created
        }

        writer?.enqueue { batch in
            batch.upsertBook(updated)
            if let entry { batch.upsertHistory(entry) }
        }

        if let jfId = updated.jellyfinItemId {
            jellyfinClient.scheduleReadingProgressSync(
                itemId: jfId,
                currentPage: clampedPage,
                totalPages: totalPages,
                isCompleted: completed,
            )
        }
    }

    public func updatePerBookReaderOptions(
        bookId: String,
        direction: ReadingDirection?,
        singleCover: Bool?,
        spreadShift: Bool?,
    ) {
        mutateReaderOptions(bookId: bookId) { book in
            book.preferredDirection = direction
            book.singleCoverOverride = singleCover
            book.spreadShiftOverride = spreadShift
        }
    }

    /// Extended per-book reader options. `nil` means "follow the global setting".
    public func updatePerBookReaderOptions( // swiftlint:disable:this function_parameter_count
        bookId: String,
        direction: ReadingDirection?,
        singleCover: Bool?,
        spreadShift: Bool?,
        spreadMode: SpreadMode?,
        verticalMode: Bool?,
        marginCrop: Bool?,
    ) {
        mutateReaderOptions(bookId: bookId) { book in
            book.preferredDirection = direction
            book.singleCoverOverride = singleCover
            book.spreadShiftOverride = spreadShift
            book.preferredSpreadMode = spreadMode
            book.preferredVerticalMode = verticalMode
            book.preferredMarginCrop = marginCrop
        }
    }

    private func mutateReaderOptions(bookId: String, _ mutate: (inout MangaItem) -> Void) {
        guard let result = catalog.update(id: bookId, mutate), result.impact != .none else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)
    }

    public func toggleFavorite(bookId: String) {
        guard let result = catalog.update(id: bookId, { $0.isFavorite.toggle() }) else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)

        if let jfId = result.book.jellyfinItemId, jellyfinClient.isConnected {
            let newFavorite = result.book.isFavorite
            Task {
                await jellyfinClient.syncFavorite(itemId: jfId, isFavorite: newFavorite)
            }
        }
    }

    // MARK: - Bookmarks

    // swiftlint:disable:next function_parameter_count
    public func upsertBookmark(
        book: MangaItem,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String?,
        note: String,
        ribbonColor: BookmarkRibbonColor,
    ) {
        let mark: ShioriBookmark
        if var existing = readingState.bookmark(forBookId: book.id, pageIndex: pageIndex) {
            existing.note = note
            existing.ribbonColor = ribbonColor
            existing.chapterTitle = chapterTitle
            existing.updatedAt = Date()
            mark = existing
        } else {
            mark = ShioriBookmark(
                bookId: book.id,
                bookTitle: book.title,
                pageIndex: pageIndex,
                totalPages: totalPages,
                chapterTitle: chapterTitle,
                note: note,
                ribbonColor: ribbonColor,
            )
        }
        readingState.upsertBookmark(mark)
        writer?.enqueue { $0.upsertBookmark(mark) }
    }

    public func removeBookmark(id: String) {
        readingState.removeBookmark(id: id)
        writer?.enqueue { $0.deleteBookmark(id: id) }
    }
}
