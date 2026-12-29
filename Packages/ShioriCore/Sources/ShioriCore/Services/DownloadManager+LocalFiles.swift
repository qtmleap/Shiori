import Foundation

extension DownloadManager {
    static let discardedFileSuffix = ".deleted"

    // MARK: - Local File Index

    func applyFileNames(_ names: Set<String>) {
        cachedFileNames = names
        cachedFileStems = Set(names.map { ($0 as NSString).deletingPathExtension })
    }

    /// Re-scans `booksDirectory` (names + sizes) off the main thread, then refreshes `downloadedBytes`
    /// and the states of already-materialized `BookDownloadProgress` objects. Call on foreground return.
    /// A scan overtaken by an import, download or deletion is discarded and repeated.
    public func refreshLocalFileIndex() {
        ledger.retryFailedSave()
        let directory = booksDirectory
        let scanLocalFiles = scanLocalFiles
        let generation = localMutationGeneration
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let scan = await scanLocalFiles(directory)
            guard !Task.isCancelled, let self else { return }
            guard generation == localMutationGeneration else {
                refreshLocalFileIndex()
                return
            }
            let namesChanged = cachedFileNames != scan.names
            if namesChanged {
                applyFileNames(scan.names)
                localFilesRevision &+= 1
            }
            if downloadedBytes != scan.totalBytes {
                downloadedBytes = scan.totalBytes
            }
            for (bookId, progress) in progressById where !isTransferInFlight(bookId: bookId) {
                if case .failed = progress.state {
                    continue
                }
                let onDisk = self.expectedFileNameById[bookId].map(self.cachedFileNames.contains) ?? self.cachedFileStems
                    .contains(bookId)
                progress.set(onDisk ? .downloaded : .notDownloaded)
            }
            if namesChanged {
                onLocalFilesRescanned?()
            }
        }
    }

    /// Removes what a deletion left behind when the app was terminated during it.
    func removeDiscardedFiles(among names: [String]) {
        Self.removeInBackground(names.filter { $0.hasSuffix(Self.discardedFileSuffix) }
            .map { booksDirectory.appendingPathComponent($0) })
    }

    nonisolated static func scanDirectory(_ directory: URL) async -> LocalFileScan {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles],
        )) ?? []
        var names = Set<String>()
        var total: Int64 = 0
        for url in urls {
            names.insert(url.lastPathComponent)
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return LocalFileScan(names: names, totalBytes: total)
    }

    /// Registers a file that was just written into `booksDirectory` (import / sample seed).
    /// Without `sizeBytes`, `downloadedBytes` follows from a re-scan: a separate size lookup could finish after a scan
    /// that already counted the file, or after its deletion.
    public func registerLocalFile(named fileName: String, bookId: String? = nil, sizeBytes: Int64? = nil) {
        localMutationGeneration &+= 1
        let inserted = cachedFileNames.insert(fileName).inserted
        cachedFileStems.insert((fileName as NSString).deletingPathExtension)
        if inserted {
            localFilesRevision &+= 1
            if let sizeBytes {
                downloadedBytes += sizeBytes
            }
        }
        if let bookId {
            expectedFileNameById[bookId] = fileName
            progressById[bookId]?.lastErrorMessage = nil
            progressById[bookId]?.set(.downloaded)
        }
        if sizeBytes == nil {
            refreshLocalFileIndex()
        }
    }

    /// Takes the files of Jellyfin books among `books` out of device backups; for files stored by earlier versions.
    /// Imported files exist nowhere else and stay in the backup.
    func excludeDownloadsFromBackup(of books: [MangaItem]) async {
        let urls = books.filter { $0.source == .jellyfin }.compactMap(localURL(for:))
        guard !urls.isEmpty else { return }
        await Task.detached(priority: .utility) {
            for url in urls {
                FileManager.default.excludeFromBackup(url)
            }
        }.value
    }

    // MARK: - Lookups

    /// `true` when a previously downloaded or imported file for this book is still indexed and on disk.
    func hasExistingLocalFile(bookId: String) -> Bool {
        var candidates = ["\(bookId).epub"]
        if let expected = expectedFileNameById[bookId] {
            candidates.append(expected)
        }
        if cachedFileStems.contains(bookId) {
            candidates += cachedFileNames.filter { ($0 as NSString).deletingPathExtension == bookId }
        }
        return candidates.contains { name in
            cachedFileNames.contains(name)
                && FileManager.default.fileExists(atPath: booksDirectory.appendingPathComponent(name).path)
        }
    }

    /// Settles the state after an attempt that leaves the local files untouched.
    func restoreLocalState(bookId: String) {
        progressById[bookId]?.set(hasExistingLocalFile(bookId: bookId) ? .downloaded : .notDownloaded)
    }

    public func localURL(for item: MangaItem) -> URL? {
        if let fileName = item.localFileName {
            return booksDirectory.appendingPathComponent(fileName)
        }
        let defaultName = "\(item.id).\(item.fileExtension)"
        if cachedFileNames.contains(defaultName) {
            return booksDirectory.appendingPathComponent(defaultName)
        }
        if item.fileExtension != "epub", cachedFileNames.contains("\(item.id).epub") {
            return booksDirectory.appendingPathComponent("\(item.id).epub")
        }
        return nil
    }

    private func fileExists(for item: MangaItem) -> Bool {
        Self.hasFile(for: item, among: cachedFileNames)
    }

    nonisolated static func hasFile(for item: MangaItem, among names: Set<String>) -> Bool {
        if let fileName = item.localFileName {
            return names.contains(fileName)
        }
        return names.contains("\(item.id).\(item.fileExtension)") || names.contains("\(item.id).epub")
    }

    /// `true` when the book's file is present locally. Subscribes the caller to `localFilesRevision` only
    /// (not to per-book progress), so list filtering is not invalidated by download progress ticks.
    public func hasLocalFile(_ item: MangaItem) -> Bool {
        _ = localFilesRevision
        return fileExists(for: item)
    }

    /// Per-book observable progress. Reading `.state` from a view subscribes to this book only.
    public func progress(for item: MangaItem) -> BookDownloadProgress {
        if let existing = progressById[item.id] {
            if let fileName = item.localFileName, expectedFileNameById[item.id] != fileName {
                expectedFileNameById[item.id] = fileName
                if !isTransferInFlight(bookId: item.id), cachedFileNames.contains(fileName) {
                    existing.set(.downloaded)
                }
            }
            return existing
        }
        expectedFileNameById[item.id] = item.localFileName ?? "\(item.id).\(item.fileExtension)"
        let created = BookDownloadProgress(bookId: item.id, state: fileExists(for: item) ? .downloaded : .notDownloaded)
        progressById[item.id] = created
        return created
    }

    /// Per-book observable progress when only the ID is known. Prefer `progress(for: MangaItem)` when the item is
    /// available (it resolves custom `localFileName`s precisely).
    public func progress(for bookId: String) -> BookDownloadProgress {
        if let existing = progressById[bookId] {
            return existing
        }
        let created = BookDownloadProgress(
            bookId: bookId,
            state: cachedFileStems.contains(bookId) ? .downloaded : .notDownloaded,
        )
        progressById[bookId] = created
        return created
    }

    /// Observation-friendly: subscribes the caller to this book's `BookDownloadProgress` only.
    public func isDownloaded(_ item: MangaItem) -> Bool {
        progress(for: item).state.isDownloaded
    }

    /// Observation-friendly: subscribes the caller to this book's `BookDownloadProgress` only.
    public func state(for item: MangaItem) -> DownloadState {
        progress(for: item).state
    }

    /// Back-compat snapshot of all non-idle states (not observation-granular; avoid in views).
    public var states: [String: DownloadState] {
        _ = localFilesRevision
        var result: [String: DownloadState] = [:]
        for (id, progress) in progressById where progress.state != .notDownloaded {
            result[id] = progress.state
        }
        return result
    }

    // MARK: - Deletion

    /// Also ends a running download, which would otherwise bring the file back. When the file cannot be removed, the
    /// book stays downloaded and its progress says why, so that the deletion can be repeated.
    @discardableResult
    public func deleteDownloadedFile(for item: MangaItem) -> LocalFileDeletionResult {
        deleteDownloadedFiles(for: [item])
    }

    /// The same for any number of books.
    @discardableResult
    func deleteDownloadedFiles(for items: [MangaItem]) -> LocalFileDeletionResult {
        cancelDownloads(bookIds: Set(items.map(\.id)))

        var failures: [String: any Error] = [:]
        do {
            failures = try removeVerifiedFiles(of: items, includeDiscardedLeftovers: false).books
        } catch {
            for item in items {
                failures[item.id] = error
            }
        }
        var deletedBookIds: Set<String> = []
        for item in items {
            if let error = failures[item.id] {
                let progress = progress(for: item)
                progress.lastErrorMessage = error.localizedDescription
                progress.set(.downloaded)
            } else {
                deletedBookIds.insert(item.id)
                ledger.discardCompletion(bookId: item.id)
                expectedFileNameById[item.id] = nil
                lastAppliedQualityById[item.id] = nil
                progressById[item.id]?.lastErrorMessage = nil
                progressById[item.id]?.set(.notDownloaded)
            }
        }
        return LocalFileDeletionResult(deletedBookIds: deletedBookIds, failures: failures)
    }

    static func removeInBackground(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task.detached(priority: .utility) {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
