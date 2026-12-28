import Foundation

extension LibraryStore {
    // MARK: - Reading Progress

    public func updateReadingProgress(
        bookId: String,
        currentPage: Int,
        totalPages: Int,
        recordHistory: Bool = true,
    ) {
        updateReadingProgress(bookId: bookId, ReadingProgressUpdate(
            currentPage: currentPage,
            totalPages: totalPages,
            recordHistory: recordHistory,
        ))
    }

    /// Saves a reading position and queues it for the server. Completion is sticky: turning back in a finished book
    /// keeps it finished; only `markAsUnread` clears it.
    public func updateReadingProgress(bookId: String, _ update: ReadingProgressUpdate) {
        guard let existing = catalog.peek(id: bookId) ?? hiddenRemoteBooks[bookId] else { return }
        let totalPages = update.totalPages > 0 ? update.totalPages : existing.totalPages
        let page = max(0, min(update.currentPage, max(0, totalPages - 1)))
        let reachedEnd = update.isAtEnd ?? ReadingProgressMath.isCompleted(
            resumePage: page,
            maxVisiblePage: update.maxVisiblePage,
            totalPages: totalPages,
        )
        let completed = existing.isCompleted || reachedEnd
        let now = Date()
        // Hidden by a Jellyfin reconciliation while the reader still had it open: progress, live state and history are
        // kept so they are intact when the book reappears (it stays out of continue-reading meanwhile).
        guard let edit = editBook(id: bookId, { book in
            book.currentPage = page
            book.chapterProgress = update.chapterProgress.isFinite ? min(max(update.chapterProgress, 0), 1) : 0
            book.totalPages = totalPages
            book.isCompleted = completed
            book.lastReadDate = now
            book.syncedPositionTicks = nil
            book.syncedProgressRatio = nil
        }) else { return }

        if !edit.isHidden {
            // Page turns inside the active book are silent; a status flip, or switching to another book
            // (series "latest activity" ordering), refreshes derived groupings once.
            var impact = edit.impact
            if lastActiveBookId != bookId {
                lastActiveBookId = bookId
                impact = max(impact, .derived)
            }
            catalog.publish(impact)
        }
        readingState.state(for: edit.book).apply(edit.book)
        if !edit.isHidden {
            readingState.noteReadingActivity(bookId: bookId, isCompleted: completed, hasLastRead: true)
        }

        var entry: ReadingHistoryEntry?
        if update.recordHistory {
            let created = ReadingHistoryEntry(
                bookId: bookId,
                bookTitle: edit.book.title,
                pageIndex: page,
                totalPages: totalPages,
                readAt: now,
            )
            readingState.recordHistory(created)
            entry = created
        }
        let action: JellyfinProgressSyncAction = !existing.isCompleted && completed ? .markCompleted : .updatePosition
        commitUserDataEdit(edit.book, .progress(action), history: entry)
    }

    /// Stores what opening the file revealed (page count, direction) and resolves a synced position that was waiting
    /// for the page count. Opening is not reading: completion, `lastReadDate`, history and the server are untouched.
    /// Pass `EPUBDocument.isImageOnly` as `isImageBook`; books with text pages keep their chapter progress.
    public func recordOpenedBookMetadata(
        bookId: String,
        totalPages: Int,
        direction: ReadingDirection?,
        isImageBook: Bool = false,
    ) {
        mutateReaderOptions(bookId: bookId) { book in
            book.resolveSyncedProgressIfNeeded(totalPages: totalPages, isImageBook: isImageBook)
            if book.preferredDirection == nil {
                book.preferredDirection = direction
            }
        }
    }

    /// Resets position and completion, locally and on the server.
    public func markAsUnread(bookId: String) {
        guard let edit = editBook(id: bookId, { book in
            book.currentPage = 0
            book.chapterProgress = 0
            book.syncedPositionTicks = nil
            book.syncedProgressRatio = nil
            book.isCompleted = false
            book.lastReadDate = nil
        }) else { return }
        catalog.publish(edit.impact)
        readingState.existingState(for: bookId)?.apply(edit.book)
        readingState.noteReadingActivity(bookId: bookId, isCompleted: false, hasLastRead: false)
        commitUserDataEdit(edit.book, .progress(.markUnplayed))
    }

    private struct BookEdit {
        var book: MangaItem
        /// `.none` for hidden rows (they are not in the catalog).
        var impact: CatalogStore.ChangeImpact
        var isHidden: Bool
    }

    /// Mutates a visible or hidden row in memory; the caller publishes and persists.
    private func editBook(id: String, _ mutate: (inout MangaItem) -> Void) -> BookEdit? {
        if let result = catalog.update(id: id, mutate) {
            return BookEdit(book: result.book, impact: result.impact, isHidden: false)
        }
        return mutateHiddenRemoteBook(id: id, mutate).map { BookEdit(book: $0, impact: .none, isHidden: true) }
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
        guard let result = catalog.update(id: bookId, mutate) else {
            if let hiddenRow = mutateHiddenRemoteBook(id: bookId, mutate) {
                readingState.existingState(for: bookId)?.apply(hiddenRow)
            }
            return
        }
        guard result.impact != .none else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)
    }

    public func toggleFavorite(bookId: String) {
        guard let edit = editBook(id: bookId, { $0.isFavorite.toggle() }) else { return }
        catalog.publish(edit.impact)
        readingState.existingState(for: bookId)?.apply(edit.book)
        commitUserDataEdit(edit.book, .favorite)
    }

    // MARK: - Jellyfin Push Ownership

    /// Jellyfin item ID to push user data (progress / favorite) for, or `nil` when the row is not verified as owned
    /// by `session`: it must be a visible Jellyfin row stamped by a reconciliation with exactly this session's
    /// server ID **and** user ID (and pass `JellyfinLibraryScope.owns`). Unstamped legacy rows, other servers or
    /// accounts, hidden rows, local imports and samples stay local-only.
    public nonisolated static func jellyfinPushItemId(for book: MangaItem, session: JellyfinServerSession?) -> String? {
        guard let session, book.source == .jellyfin, book.remoteMissingSince == nil,
              let itemId = book.jellyfinItemId?.trimmingCharacters(in: .whitespacesAndNewlines), !itemId.isEmpty
        else { return nil }
        let scope = JellyfinLibraryScope(session: session)
        guard let serverId = scope.stableServerId, let userId = scope.stableUserId,
              book.jellyfinServerId == serverId, book.jellyfinUserId == userId, scope.owns(book)
        else { return nil }
        return itemId
    }

    // MARK: - Bookmarks

    /// Edits the bookmark `existingId`, which keeps its position; otherwise the bookmark of an image page, or creates one.
    /// Text chapters (`chapterProgress` given) can hold any number of bookmarks.
    public func upsertBookmark( // swiftlint:disable:this function_parameter_count
        existingId: String? = nil,
        book: MangaItem,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String?,
        chapterProgress: Double? = nil,
        note: String,
        ribbonColor: BookmarkRibbonColor,
    ) {
        let mark: ShioriBookmark
        let edited = existingId.flatMap { id in readingState.bookmarks(forBookId: book.id).first { $0.id == id } }
        let onSamePage = chapterProgress == nil
            ? readingState.bookmark(forBookId: book.id, pageIndex: pageIndex) { $0.chapterProgress == nil }
            : nil
        if var existing = edited ?? onSamePage {
            existing.note = note
            existing.ribbonColor = ribbonColor
            if edited == nil || existing.pageIndex == pageIndex {
                existing.chapterTitle = chapterTitle
            }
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
                chapterProgress: chapterProgress.map { $0.isFinite ? min(max($0, 0), 1) : 0 },
            )
        }
        readingState.upsertBookmark(mark)
        writer?.enqueue { $0.upsertBookmark(mark) }
    }

    public func removeBookmark(id: String) {
        readingState.removeBookmark(id: id)
        writer?.enqueue { $0.deleteBookmark(id: id) }
    }

    // MARK: - History

    /// Forgets what the current viewer has read recently, also entries beyond `ReadingStateStore.historyLimit`, which would
    /// otherwise move up. Other accounts' history, reading progress and bookmarks stay.
    public func clearReadingHistory() {
        let ownIds = LibraryAccountPartition(allKnownBooks, context: accountContext).annotatedBookIds
        let cleared = readingState.clearHistory(ofBooks: ownIds)
        guard !cleared.isEmpty else { return }
        writer?.enqueue { batch in cleared.forEach { batch.deleteHistory(forBookId: $0) } }
    }
}
