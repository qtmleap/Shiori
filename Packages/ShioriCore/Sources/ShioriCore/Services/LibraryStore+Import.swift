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

    /// A bundled sample whose file is in place and readable.
    private struct PreparedSample: Sendable {
        let spec: SampleEPUBGenerator.SampleSpec
        let sizeBytes: Int64
    }

    /// Adds the bundled sample books, blocking until their files are written. The UI uses `seedSampleEPUBsAsync()`.
    public func seedSampleEPUBs() {
        let directory = downloadManager.booksDirectory
        addSamples(SampleEPUBGenerator.defaultSamples.compactMap { Self.prepareSample($0, in: directory) })
    }

    /// Adds the bundled sample books, drawing and archiving their pages off the main actor.
    /// Returns how many samples are in the library with a readable file.
    @discardableResult
    public func seedSampleEPUBsAsync() async -> Int {
        if !catalog.isLoaded {
            await waitUntilLoaded()
        }
        guard !isErasingLibrary else { return 0 }
        let generation = erasureGeneration
        let directory = downloadManager.booksDirectory
        let preparing = Task.detached(priority: .userInitiated) {
            SampleEPUBGenerator.defaultSamples.compactMap { Self.prepareSample($0, in: directory) }
        }
        // An erasure waits for this, so no file appears after the directory was emptied.
        let importId = UUID()
        runningImports[importId] = Task { _ = await preparing.value }
        defer { runningImports[importId] = nil }
        let prepared = await preparing.value
        // The library was erased meanwhile, including these files.
        guard generation == erasureGeneration else { return 0 }
        addSamples(prepared)
        return prepared.count
    }

    /// Keeps a readable file that is already there. Otherwise writes the sample to a temporary file, checks it and only
    /// then moves it into place, so a partial or broken book is never left under the sample's name.
    private nonisolated static func prepareSample(
        _ spec: SampleEPUBGenerator.SampleSpec,
        in directory: URL,
    ) -> PreparedSample? {
        let manager = FileManager.default
        let destination = directory.appendingPathComponent(spec.fileName)
        if let existing = try? DownloadValidator.validateBookFile(at: destination) {
            return PreparedSample(spec: spec, sizeBytes: existing.sizeBytes)
        }
        let temporary = manager.temporaryDirectory.appendingPathComponent("sample-\(UUID().uuidString).epub")
        defer { try? manager.removeItem(at: temporary) }
        do {
            try SampleEPUBGenerator.generateEPUB(spec: spec, at: temporary)
            let metadata = try DownloadValidator.validateBookFile(at: temporary)
            do {
                if manager.fileExists(atPath: destination.path) {
                    _ = try manager.replaceItemAt(destination, withItemAt: temporary)
                } else {
                    try manager.moveItem(at: temporary, to: destination)
                }
            } catch {
                // Another seeding may have put the same sample there meanwhile.
                _ = try DownloadValidator.validateBookFile(at: destination)
            }
            EPUBParser.evictCachedDocument(for: destination)
            return PreparedSample(spec: spec, sizeBytes: metadata.sizeBytes)
        } catch {
            return nil
        }
    }

    private func addSamples(_ samples: [PreparedSample]) {
        guard !samples.isEmpty else { return }
        var created: [MangaItem] = []
        let existingFileNames = Set(catalog.peekAll().compactMap(\.localFileName))
        for sample in samples {
            let spec = sample.spec
            let bookId = "sample-\(spec.fileName)"
            downloadManager.registerLocalFile(named: spec.fileName, bookId: bookId, sizeBytes: sample.sizeBytes)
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
                fileSizeBytes: sample.sizeBytes,
                currentPage: 0,
                totalPages: spec.pageCount,
                isCompleted: false,
                isFavorite: spec.volumeNumber == 1,
                preferredDirection: .rtl,
                shelfIds: spec.volumeNumber == 1 ? [] : ["shelf-tsundoku"],
                tags: ["サンプル", "EPUB 3.0", spec.isVerticalText ? "縦書き" : "右開き"],
            )
            created.append(item)
        }
        catalog.insert(created, atFront: false)
        readingState.seed(created)
        settingsStore.didSeedSamples = true
        settingsStore.save()
        writer?.upsertBooks(created)
    }

    // MARK: - Local Import (background)

    /// Imports several files one after another and returns once they are saved. Files that cannot be read or saved are
    /// skipped and leave nothing behind, so they can be imported again. The books appear in the library all at once, but each
    /// row is queued for saving right away: if the app ends meanwhile, the next launch shows what was imported until then.
    public func importLocalBooks(from securityScopedURLs: [URL]) async -> LocalImportSummary {
        guard !securityScopedURLs.isEmpty else { return LocalImportSummary(imported: [], firstErrorMessage: nil) }
        if !catalog.isLoaded {
            await waitUntilLoaded()
        }
        guard !persistenceLoadFailed, let writer, !writer.isReadOnly else {
            return LocalImportSummary(imported: [], firstErrorMessage: Self.persistenceUnavailableMessage)
        }
        let generation = erasureGeneration
        var inserted: [QueuedImport] = []
        var firstErrorMessage: String?
        for url in securityScopedURLs {
            do {
                try await inserted.append(readLocalBook(from: url, generation: generation))
            } catch {
                firstErrorMessage = firstErrorMessage ?? error.localizedDescription
            }
        }
        // The library was erased meanwhile, together with everything read until then.
        if generation != erasureGeneration {
            removeBooks(inserted.map(\.item))
            inserted.removeAll()
        }
        insertIntoLibrary(inserted)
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
        if !inserted.isEmpty {
            pruneSampleBooksIfRealLibraryExists()
        }
        return LocalImportSummary(imported: inserted.map(\.item), firstErrorMessage: firstErrorMessage)
    }

    private struct ImportedEPUB: Sendable {
        let item: MangaItem
        let derived: BookDerived
        let sizeBytes: Int64?
    }

    /// A book whose file is in place and whose row is queued, but that is not in the catalog yet.
    private struct QueuedImport {
        let item: MangaItem
        let derived: BookDerived
        /// Of the write that saves it; `nil` when the database is read-only.
        let sequence: Int64?
    }

    /// Imports one file without waiting until it is saved. User-facing imports go through `importLocalBooks(from:)`.
    public func importLocalEPUB(from securityScopedURL: URL) async throws -> MangaItem {
        let imported = try await readLocalBook(from: securityScopedURL, generation: erasureGeneration)
        insertIntoLibrary([imported])
        pruneSampleBooksIfRealLibraryExists()
        return imported.item
    }

    /// Puts the books at the front of the library, the last one first.
    private func insertIntoLibrary(_ imports: [QueuedImport]) {
        catalog.insert(imports.reversed().map { ($0.item, $0.derived) }, atFront: true)
        readingState.seed(imports.map(\.item))
    }

    /// Copies and parses a book file off the main thread and queues its row. The caller has to insert it into the library.
    /// The security scope stays open for the whole operation.
    /// - Parameter generation: `erasureGeneration` when the import started.
    private func readLocalBook(from securityScopedURL: URL, generation: Int) async throws -> QueuedImport {
        guard !isErasingLibrary, generation == erasureGeneration else { throw CancellationError() }
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                securityScopedURL.stopAccessingSecurityScopedResource()
            }
        }
        let booksDirectory = downloadManager.booksDirectory

        let reading = Task.detached(priority: .userInitiated) { () throws -> ImportedEPUB in
            let givenExtension = securityScopedURL.pathExtension.lowercased()
            let ext = if PDFDocumentReader.isPDF(at: securityScopedURL) {
                "pdf"
            } else {
                givenExtension.isEmpty ? "epub" : givenExtension
            }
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
        return QueuedImport(
            item: item,
            derived: imported.derived,
            sequence: writer?.enqueue { $0.upsertBook(item) },
        )
    }
}
