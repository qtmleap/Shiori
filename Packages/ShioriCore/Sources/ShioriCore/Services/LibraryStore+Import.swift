import Foundation

/// Result of importing several files at once.
public struct LocalImportSummary: Sendable, Equatable {
    public let imported: [MangaItem]
    /// Why the first unreadable file was skipped; `nil` when all were imported.
    public let firstErrorMessage: String?

    public init(imported: [MangaItem], firstErrorMessage: String?) {
        self.imported = imported
        self.firstErrorMessage = firstErrorMessage
    }
}

extension LibraryStore {
    // MARK: - Jellyfin Folder Cache

    public func cachedJellyfinFolder(parentId: String) -> [JellyfinBaseItem] {
        guard let key = folderScopeKey, let dataStore else { return [] }
        return dataStore.fetchCachedJellyfinFolder(serverId: key, parentId: parentId)
    }

    /// Small, infrequent write kept on the same (main) context as `cachedJellyfinFolder` reads to avoid
    /// cross-context staleness.
    public func cacheJellyfinFolder(parentId: String, items: [JellyfinBaseItem]) {
        guard let key = folderScopeKey, let dataStore, !persistenceLoadFailed, !isRecoveringPersistence else { return }
        dataStore.saveJellyfinFolder(serverId: key, parentId: parentId, items: items)
    }

    /// Two users of one server may see different folders, so listings are stored per account.
    private var folderScopeKey: String? {
        jellyfinClient.session.map(JellyfinLibraryScope.init(session:))?.folderScopeKey
    }

    // MARK: - Samples

    /// Removes the bundled sample books once real Jellyfin or local books exist. Samples the user has read or bookmarked
    /// stay until the user removes them.
    public func pruneSampleBooksIfRealLibraryExists() {
        let all = catalog.peekAll()
        guard all.contains(where: { $0.source != .sample }) else { return }
        let samples = all.filter { $0.source == .sample }
        guard !samples.isEmpty else { return }
        let annotatedIds = Set(readingState.allPersistedBookmarks.map(\.bookId))
            .union(readingState.allPersistedHistory.map(\.bookId))
        removeBooks(samples.filter { !annotatedIds.contains($0.id) && !Self.hasReadingProgress($0) })
    }

    private static func hasReadingProgress(_ book: MangaItem) -> Bool {
        book.currentPage > 0 || book.chapterProgress > 0 || book.isCompleted || book.lastReadDate != nil
    }

    public func seedSampleEPUBs() {
        var created: [(book: MangaItem, derived: BookDerived?)] = []
        let existingFileNames = Set(catalog.peekAll().compactMap(\.localFileName))
        for spec in SampleEPUBGenerator.defaultSamples {
            let dest = downloadManager.booksDirectory.appendingPathComponent(spec.fileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? SampleEPUBGenerator.generateEPUB(spec: spec, at: dest)
            }
            let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let bookId = "sample-\(spec.fileName)"
            downloadManager.registerLocalFile(named: spec.fileName, bookId: bookId, sizeBytes: size)
            guard !existingFileNames.contains(spec.fileName) else { continue }
            let item = MangaItem(
                id: bookId,
                title: spec.title,
                seriesName: spec.seriesName,
                volumeNumber: spec.volumeNumber,
                author: spec.author,
                overview: nil,
                source: .sample,
                localFileName: spec.fileName,
                fileExtension: "epub",
                fileSizeBytes: size,
                currentPage: 0,
                totalPages: spec.pageCount,
                isCompleted: false,
                isFavorite: spec.volumeNumber == 1,
                preferredDirection: .rtl,
                shelfIds: spec.volumeNumber == 1 ? [] : ["shelf-tsundoku"],
                tags: ["サンプル", "EPUB 3.0", "右開き"],
            )
            created.append((item, nil))
        }
        catalog.insert(created, atFront: false)
        readingState.seed(created.map(\.book))
        settingsStore.didSeedSamples = true
        settingsStore.save()
        writer?.upsertBooks(created.map(\.book))
    }

    // MARK: - Local Import (background)

    /// Imports several files one after another and returns once they are saved. Files that cannot be read or saved are
    /// skipped and leave nothing behind, so they can be imported again.
    public func importLocalBooks(from securityScopedURLs: [URL]) async -> LocalImportSummary {
        guard !securityScopedURLs.isEmpty else { return LocalImportSummary(imported: [], firstErrorMessage: nil) }
        if !catalog.isLoaded { await waitUntilLoaded() }
        guard !persistenceLoadFailed, let writer, !writer.isReadOnly else {
            return LocalImportSummary(imported: [], firstErrorMessage: Self.persistenceUnavailableMessage)
        }
        var inserted: [InsertedImport] = []
        var firstErrorMessage: String?
        for url in securityScopedURLs {
            do {
                try await inserted.append(insertLocalBook(from: url))
            } catch {
                firstErrorMessage = firstErrorMessage ?? error.localizedDescription
            }
        }
        var writeError: any Error = PersistenceWriteError.readOnlyStore
        do {
            try await writer.flush()
        } catch {
            writeError = error
        }
        // Not simply all or nothing: some may have been committed before a failure, and a database that became read-only
        // meanwhile drops writes without one.
        let unsaved = inserted.filter { ($0.sequence ?? .max) > writer.committedSequence }.map(\.item)
        if !unsaved.isEmpty {
            removeBooks(unsaved)
            let unsavedIds = Set(unsaved.map(\.id))
            inserted.removeAll { unsavedIds.contains($0.item.id) }
            firstErrorMessage = firstErrorMessage ?? writeError.localizedDescription
        }
        // Not before: a failed import must not cost the user the samples.
        if !inserted.isEmpty { pruneSampleBooksIfRealLibraryExists() }
        return LocalImportSummary(imported: inserted.map(\.item), firstErrorMessage: firstErrorMessage)
    }

    private struct ImportedEPUB: Sendable {
        let item: MangaItem
        let derived: BookDerived
        let sizeBytes: Int64?
    }

    private struct InsertedImport {
        let item: MangaItem
        /// Of the write that saves it; `nil` when the database is read-only.
        let sequence: Int64?
    }

    /// Imports one file without waiting until it is saved. User-facing imports go through `importLocalBooks(from:)`.
    public func importLocalEPUB(from securityScopedURL: URL) async throws -> MangaItem {
        let item = try await insertLocalBook(from: securityScopedURL).item
        pruneSampleBooksIfRealLibraryExists()
        return item
    }

    /// Copies and parses an EPUB off the main thread, then inserts it at the front of the library.
    /// The security scope stays open for the whole operation.
    private func insertLocalBook(from securityScopedURL: URL) async throws -> InsertedImport {
        guard !isErasingLibrary else { throw CancellationError() }
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }
        let booksDirectory = downloadManager.booksDirectory
        let generation = erasureGeneration

        let reading = Task.detached(priority: .userInitiated) { () throws -> ImportedEPUB in
            let ext = securityScopedURL.pathExtension.lowercased().isEmpty ? "epub" : securityScopedURL.pathExtension
                .lowercased()
            let bookId = UUID().uuidString
            let destFileName = "\(bookId).\(ext)"
            let destURL = booksDirectory.appendingPathComponent(destFileName)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: securityScopedURL, to: destURL)
            let doc: EPUBDocument
            do {
                doc = try EPUBParser.openCached(url: destURL)
                guard doc.pageCount > 0 else { throw EPUBParserError.emptyBook }
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                throw error
            }
            let rawTitle = doc.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = securityScopedURL.deletingPathExtension().lastPathComponent
            let title = (rawTitle?.isEmpty == false) ? rawTitle! : fileName
            // The title in a comic archive is that of the single volume ("Romance Dawn"), so it does not name the series.
            let namingSource = ["cbz", "zip"].contains(ext) ? fileName : title
            let size = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let item = LibrarySyncPlanner.sanitizeBook(MangaItem(
                id: bookId,
                title: title,
                seriesName: doc.metadata.series ?? MangaItem.inferSeriesName(from: namingSource),
                volumeNumber: doc.metadata.volumeNumber ?? MangaItem.inferVolumeNumber(from: namingSource),
                author: doc.metadata.author,
                source: .local,
                localFileName: destFileName,
                fileExtension: ext,
                fileSizeBytes: size,
                currentPage: 0,
                totalPages: doc.pageCount,
                preferredDirection: doc.metadata.pageProgressionDirection,
            ))
            return ImportedEPUB(item: item, derived: BookDerived(book: item), sizeBytes: size)
        }
        let importId = UUID()
        runningImports[importId] = Task { _ = await reading.result }
        defer { runningImports[importId] = nil }
        let imported = try await reading.value

        let item = imported.item
        guard generation == erasureGeneration else {
            try? FileManager.default.removeItem(at: booksDirectory.appendingPathComponent(item.localFileName ?? item.id))
            throw CancellationError()
        }
        downloadManager.registerLocalFile(named: item.localFileName ?? "", bookId: item.id, sizeBytes: imported.sizeBytes)
        catalog.insert([(item, imported.derived)], atFront: true)
        readingState.seed([item])
        return InsertedImport(item: item, sequence: writer?.enqueue { $0.upsertBook(item) })
    }
}
