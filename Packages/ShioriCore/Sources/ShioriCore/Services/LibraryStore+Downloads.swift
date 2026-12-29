import Foundation

/// Facts gathered from a freshly downloaded EPUB before the catalog entry is updated.
struct DownloadedBookInfo: Sendable {
    let size: Int64?
    let pageCount: Int
    let direction: ReadingDirection?
    let isImageBook: Bool

    /// Blocking; `nil` when the file cannot be read as a book.
    static func read(from localURL: URL) -> DownloadedBookInfo? {
        let size = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        // Cached open: the reader usually opens this book right after downloading.
        guard let doc = try? EPUBParser.openCached(url: localURL), doc.pageCount > 0 else { return nil }
        return DownloadedBookInfo(
            size: size,
            pageCount: doc.pageCount,
            direction: doc.metadata.pageProgressionDirection,
            isImageBook: doc.isImageOnly,
        )
    }
}

extension LibraryStore {
    // MARK: - Downloads

    /// Receives the results of all downloads, also of those that finished while the app was not running.
    func observeDownloads() {
        downloadManager.onBackgroundDownloadCommitted = { [weak self] result in
            await self?.finishDownload(result)
        }
        downloadManager.onDownloadFailed = { [weak self] bookId, error in
            self?.onDownloadEvent?(.failed(bookId: bookId, message: error.localizedDescription))
        }
        downloadManager.onLocalFilesRescanned = { [weak self] in
            // A load that is still running splits the library with the new names itself.
            guard let self, catalog.isLoaded, !isErasingLibrary else { return }
            republishRetainedDownloads()
        }
        downloadManager.onAuthenticationRefused = { [weak self] accessToken in
            self?.jellyfinClient.noteAuthenticationRefusal(ofToken: accessToken)
        }
        if boundScope != nil {
            downloadManager.cancelDownloads(notMatchingScope: boundScope)
        }
        downloadManager.resumeWaitingDownloads(with: jellyfinClient)
    }

    /// Queues a download; the outcome is reported through `onDownloadEvent`.
    public func downloadBook(_ item: MangaItem) {
        downloadBooks([item])
    }

    /// Queues several downloads at once, in the given order. Prefer this to a loop over `downloadBook(_:)`, which writes the
    /// download ledger for every book.
    public func downloadBooks(_ items: [MangaItem]) {
        downloadManager.startDownloads(
            items: items,
            jellyfinClient: jellyfinClient,
            quality: settingsStore.settings.downloadQuality,
        )
    }

    /// Returns after the book's row is on disk. If it cannot be saved, the completion record stays in the ledger and
    /// `finalizeRecordedDownloads()` repeats this after the next successful load.
    private func finishDownload(_ result: DownloadCompletionResult) async {
        // Captured before suspending: the attempt itself has already ended.
        let generation = downloadManager.downloadGeneration(for: result.bookId)
        let token = downloadManager.ledger.completion(forBookId: result.bookId)?.token
        if let token {
            finalizingDownloads.insert(token)
        }
        await waitUntilLoaded()
        await saveDownloadedBook(result, token: token, generation: generation)
    }

    /// Finishes the downloads whose book could not be saved before: the database was not writable, or the app ended.
    func finalizeRecordedDownloads() {
        guard !persistenceLoadFailed else { return }
        let ledger = downloadManager.ledger
        let open = ledger.completions.filter { !finalizingDownloads.contains($0.token) }
        guard !open.isEmpty else { return }
        finalizingDownloads.formUnion(open.map(\.token))
        let work = open.map { (record: $0, generation: downloadManager.downloadGeneration(for: $0.bookId)) }
        Task { [weak self] in
            for (record, generation) in work {
                await self?.finalizeRecordedDownload(record, generation: generation)
            }
        }
    }

    private func finalizeRecordedDownload(_ record: PersistedDownloadCompletion, generation: Int) async {
        let localURL = downloadManager.booksDirectory.appendingPathComponent(record.fileName)
        let row = catalog.peek(id: record.bookId) ?? inactiveAccountRemoteBooks[record.bookId]
        // The row was saved after all, only the record outlived it. The file may have been optimized since.
        if let row, row.localFileName == record.fileName, row.fileSizeBytes == DownloadValidator.byteCount(of: localURL) {
            finalizingDownloads.remove(record.token)
            downloadManager.ledger.discardCompletion(bookId: record.bookId, token: record.token)
            return
        }
        let result = DownloadCompletionResult(
            bookId: record.bookId,
            localURL: localURL,
            appliedQuality: record.appliedQuality,
            serverId: record.serverId,
            userId: record.userId,
        )
        await saveDownloadedBook(result, token: record.token, generation: generation)
    }

    /// Ends the completion record `token` once the outcome is on disk, or when there is nothing to save.
    private func saveDownloadedBook(_ result: DownloadCompletionResult, token: UUID?, generation: Int) async {
        defer {
            if let token {
                finalizingDownloads.remove(token)
            }
        }
        // Nothing is known about the book yet, and nothing could be saved.
        guard !persistenceLoadFailed else { return }
        switch await finalizeDownloadedBook(result, generation: generation) {
            case .keepRecord:
                return
            case .nothingToSave:
                break
            case let .queued(sequence):
                guard let writer else { return }
                do {
                    try await writer.waitForCommit(upTo: sequence)
                } catch {
                    return
                }
        }
        if let token {
            downloadManager.ledger.discardCompletion(bookId: result.bookId, token: token)
        }
    }

    private enum FinalizedDownload {
        /// The row was changed and gets saved with this write.
        case queued(sequence: Int64)
        /// The file is unusable or its book no longer exists.
        case nothingToSave
        /// Still to be done: overtaken by another action on the book, or not possible at the moment.
        case keepRecord
    }

    private func finalizeDownloadedBook(_ result: DownloadCompletionResult, generation: Int) async -> FinalizedDownload {
        let (bookId, localURL) = (result.bookId, result.localURL)
        let readInfo = readDownloadedBookInfo
        let info = await Task.detached(priority: .utility) { readInfo(localURL) }.value
        // Deleted, cancelled or downloaded again while the file was being read: neither outcome applies any more.
        // A deletion has removed the record as well.
        guard downloadManager.downloadGeneration(for: bookId) == generation else { return .keepRecord }
        // Stored, but only a newer version of the app can read the row, and possibly the file.
        guard !skippedPersistedBookIds.contains(bookId) else { return .keepRecord }

        // Defense in depth: an unreadable file must not overwrite what the catalog knows about the book.
        guard let info else {
            reportUnreadableDownload(bookId: bookId, localURL: localURL)
            return .nothingToSave
        }
        func apply(to book: inout MangaItem) {
            book.localFileName = localURL.lastPathComponent
            if let size = info.size {
                book.fileSizeBytes = size
            }
            book.resolveSyncedProgressIfNeeded(totalPages: info.pageCount, isImageBook: info.isImageBook)
            if book.preferredDirection == nil, let direction = info.direction {
                book.preferredDirection = direction
            }
            book.optimizedQuality = result.appliedQuality == .original ? nil : result.appliedQuality
        }

        // A downloaded book must stay visible: revive it if a reconciliation hid it meanwhile.
        if !catalog.contains(id: bookId) {
            unhideRemoteBook(id: bookId)
        }
        guard let update = catalog.update(id: bookId, { apply(to: &$0) }) else {
            // Finished just before its account was switched away: the file is there when the account comes back.
            guard var row = inactiveAccountRemoteBooks[bookId] else {
                return ambiguousLegacyRemoteBooks[bookId] == nil ? .nothingToSave : .keepRecord
            }
            apply(to: &row)
            inactiveAccountRemoteBooks[bookId] = row
            return queue(row)
        }
        catalog.publish(update.impact)
        readingState.existingState(for: bookId)?.apply(update.book)
        let outcome = queue(update.book)
        republishRetainedDownloads()
        onDownloadEvent?(.completed(bookId: bookId, localURL: localURL))
        return outcome
    }

    private func queue(_ book: MangaItem) -> FinalizedDownload {
        // A read-only writer drops the row.
        writer?.enqueue { $0.upsertBook(book) }.map(FinalizedDownload.queued) ?? .keepRecord
    }

    private func reportUnreadableDownload(bookId: String, localURL: URL) {
        // Deleted while we were reading it: the state already reflects that.
        guard FileManager.default.fileExists(atPath: localURL.path) else { return }
        let message = DownloadValidationError.emptyBook.localizedDescription
        let progress = downloadManager.progress(for: bookId)
        progress.lastErrorMessage = message
        // Only a different, older file counts as a usable copy; `localURL` itself just failed to open.
        let previous = catalog.peek(id: bookId).flatMap { downloadManager.localURL(for: $0) }
        let hasPrevious = previous.map {
            $0.lastPathComponent != localURL.lastPathComponent && FileManager.default.fileExists(atPath: $0.path)
        } ?? false
        progress.set(hasPrevious ? .downloaded : .failed(message))
        onDownloadEvent?(.failed(bookId: bookId, message: message))
    }

    // MARK: - Evicting Downloads

    /// Deletes the downloaded copy of a Jellyfin book. The book stays in the library with its progress, bookmarks,
    /// history, shelves and unsent edits. Does nothing for local books and samples, whose file is the book: use
    /// `removeLocalBook(_:)`.
    ///
    /// Returns `false` when nothing was deleted. A file that could not be removed is reported through `onDownloadEvent`
    /// and the book is left as it was.
    @discardableResult
    public func deleteDownloadedFile(for item: MangaItem) -> Bool {
        guard let stored = catalog.peek(id: item.id) ?? hiddenRemoteBooks[item.id], stored.source == .jellyfin else {
            return false
        }
        let result = downloadManager.deleteDownloadedFile(for: stored)
        guard result.isComplete else {
            reportFailedDeletions(of: [stored], result)
            return false
        }
        func evict(_ book: inout MangaItem) {
            book.localFileName = nil
            book.optimizedQuality = nil
        }
        if let result = catalog.update(id: stored.id, evict) {
            catalog.publish(result.impact)
            writer?.upsertBook(result.book)
            republishRetainedDownloads()
        } else {
            mutateHiddenRemoteBook(id: stored.id, evict)
        }
        return true
    }

    // MARK: - Removing Books

    /// Whether the user may remove the book for good. Jellyfin books are managed by the server: the next sync would bring
    /// them back without their bookmarks and history.
    public static func canRemoveFromLibrary(_ item: MangaItem) -> Bool {
        item.source != .jellyfin
    }

    /// Deletes a local book or sample with its file, bookmarks and history. Decided by the stored book, not by `item`;
    /// returns `false` and changes nothing when that is a Jellyfin book or does not exist. Also `false` when the file could
    /// not be removed: the book is kept, and the error is reported through `onDownloadEvent`.
    @discardableResult
    public func removeLocalBook(_ item: MangaItem) -> Bool {
        guard let stored = catalog.peek(id: item.id), Self.canRemoveFromLibrary(stored) else { return false }
        return removeBooks([stored]).deletedBookIds.contains(stored.id)
    }

    /// Removes what the user may remove: a local book entirely, of a Jellyfin book only the downloaded copy.
    @discardableResult
    public func deleteBook(_ item: MangaItem) -> Bool {
        if let stored = catalog.peek(id: item.id), Self.canRemoveFromLibrary(stored) {
            return removeLocalBook(stored)
        }
        return deleteDownloadedFile(for: item)
    }

    /// Deletes books of any kind and account with everything stored about them. For account wipes and maintenance; user
    /// actions go through `removeLocalBook(_:)` and `deleteDownloadedFile(for:)`.
    ///
    /// Books whose files could not be removed are reported through `onDownloadEvent` and stay stored completely, so that
    /// removing them can be tried again.
    @discardableResult
    public func removeBooks(_ items: [MangaItem]) -> LocalFileDeletionResult {
        guard !items.isEmpty else { return LocalFileDeletionResult(deletedBookIds: [], failures: [:]) }
        let result = downloadManager.deleteDownloadedFiles(for: items)
        reportFailedDeletions(of: items, result)
        let ids = result.deletedBookIds
        guard !ids.isEmpty else { return result }
        catalog.remove(ids: ids)
        for id in ids {
            hiddenRemoteBooks[id] = nil
            inactiveAccountRemoteBooks[id] = nil
            ambiguousLegacyRemoteBooks[id] = nil
        }
        readingState.remove(bookIds: ids)
        if let lastActiveBookId, ids.contains(lastActiveBookId) {
            self.lastActiveBookId = nil
        }
        forgetPendingMutations(forBookIds: ids)
        writer?.enqueue { batch in
            for id in ids {
                batch.deleteBook(id: id)
                batch.deleteBookmarks(forBookId: id)
                batch.deleteHistory(forBookId: id)
                batch.deletePendingMutations(forBookId: id)
            }
        }
        return result
    }

    /// One event per book, in the order of `items`.
    private func reportFailedDeletions(of items: [MangaItem], _ result: LocalFileDeletionResult) {
        var failures = result.failures
        for item in items {
            guard let error = failures.removeValue(forKey: item.id) else { continue }
            onDownloadEvent?(.failed(bookId: item.id, message: error.localizedDescription))
        }
    }
}
