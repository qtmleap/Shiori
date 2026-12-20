import Foundation

/// Facts gathered from a freshly downloaded EPUB before the catalog entry is updated.
private struct DownloadedBookInfo: Sendable {
    let size: Int64?
    let pageCount: Int
    let direction: ReadingDirection?
}

extension LibraryStore {
    // MARK: - Downloads

    public func downloadBook(_ item: MangaItem) {
        let requestedQuality = settingsStore.settings.downloadQuality
        downloadManager.startDownload(
            item: item,
            jellyfinClient: jellyfinClient,
            quality: requestedQuality,
        ) { [weak self] result in
            guard let self else { return }
            if case let .success(localURL) = result {
                Task { @MainActor in
                    await self.finalizeDownloadedBook(
                        bookId: item.id,
                        localURL: localURL,
                        appliedQuality: requestedQuality,
                    )
                }
            }
        }
    }

    /// Removes the local EPUB copy and clears its DB optimization flag so a future re-download starts fresh.
    public func deleteDownloadedFile(for item: MangaItem) {
        downloadManager.deleteDownloadedFile(for: item)
        if let result = catalog.update(id: item.id, { book in
            book.optimizedQuality = nil
            if book.source == .jellyfin {
                book.localFileName = nil
            }
        }) {
            catalog.publish(result.impact)
            writer?.upsertBook(result.book)
        }
    }

    private func finalizeDownloadedBook(
        bookId: String,
        localURL: URL,
        appliedQuality: DownloadQuality,
    ) async {
        let info = await Task.detached(priority: .utility) { () -> DownloadedBookInfo? in
            let size = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            // Cached open: the reader usually opens this book right after downloading.
            guard let doc = try? EPUBParser.openCached(url: localURL) else {
                return DownloadedBookInfo(size: size, pageCount: 0, direction: nil)
            }
            return DownloadedBookInfo(size: size, pageCount: doc.pageCount, direction: doc.metadata.pageProgressionDirection)
        }.value

        guard let result = catalog.update(id: bookId, { book in
            book.localFileName = localURL.lastPathComponent
            if let size = info?.size { book.fileSizeBytes = size }
            if let count = info?.pageCount, count > 0 { book.totalPages = count }
            if book.preferredDirection == nil, let dir = info?.direction { book.preferredDirection = dir }
            book.optimizedQuality = appliedQuality == .original ? nil : appliedQuality
        }) else { return }
        catalog.publish(result.impact)
        readingState.existingState(for: bookId)?.apply(result.book)
        writer?.upsertBook(result.book)
    }

    // MARK: - Deletion

    public func deleteBook(_ item: MangaItem) {
        removeBooks([catalog.peek(id: item.id) ?? item])
    }

    public func removeBooks(_ items: [MangaItem]) {
        guard !items.isEmpty else { return }
        let ids = Set(items.map(\.id))
        for item in items {
            downloadManager.deleteDownloadedFile(for: item)
        }
        catalog.remove(ids: ids)
        readingState.remove(bookIds: ids)
        if let lastActiveBookId, ids.contains(lastActiveBookId) { self.lastActiveBookId = nil }
        writer?.enqueue { batch in
            for id in ids {
                batch.deleteBook(id: id)
                batch.deleteBookmarks(forBookId: id)
                batch.deleteHistory(forBookId: id)
            }
        }
    }
}
