import Foundation

extension LibraryStore {
    // MARK: - Launch Load (background)

    private struct LoadedState: Sendable {
        /// Every stored row, whoever it belongs to.
        var books: [MangaItem]
        var context: LibraryAccountPartition.Context
        /// `books` split for `context`.
        var partition: LibraryAccountPartition
        /// Keys and groupings of the visible part.
        var derived: [String: BookDerived]
        var snapshot: CatalogDerivedSnapshot
        var bookmarks: [ShioriBookmark]
        var history: [ReadingHistoryEntry]
        var shelves: [CustomShelf]
        var sanitizedChanges: [MangaItem]
        var legacySettings: ReaderSettings?
        var legacyDidSeed: Bool?
        var skippedLegacyRecordCount: Int
        var fromLegacy: Bool
    }

    /// An unreadable store must not look like an empty one: on failure there is no legacy migration, no sanitize
    /// marker, no write (which could overwrite it) and no Jellyfin reconciliation until the next successful launch.
    /// Success does not end an earlier failure yet: that waits until the library is published.
    private func loadSnapshotOrMarkFailed(_ writer: ShioriPersistenceWriter?) async -> PersistedLibrarySnapshot? {
        guard let writer else {
            markPersistenceFailed(storeOpenError ?? PersistenceWriteError.readOnlyStore)
            return nil
        }
        do {
            return try await writer.persistenceActor().loadSnapshot()
        } catch {
            markPersistenceFailed(error)
            return nil
        }
    }

    func loadPersistedState() async {
        defer {
            catalog.isLoaded = true
            flushPendingRemoteMutationsInBackground()
            finalizeRecordedDownloads()
        }
        guard let snapshot = await loadSnapshotOrMarkFailed(writer), let writer else { return }
        let needsSanitize = (defaults?.integer(forKey: Self.sanitizedVersionKey) ?? 0) < LibrarySyncPlanner.catalogSchemaVersion
        // Stored rows prove the migration happened (also on installs that migrated before the marker existed).
        if !snapshot.books.isEmpty || snapshot.skippedBookCount > 0 {
            defaults?.set(true, forKey: Self.legacyMigratedKey)
        }
        let legacyURL = defaults?.bool(forKey: Self.legacyMigratedKey) == true ? nil : legacyStateURL
        let unknownAuthor = ShioriL10n.text("作者不明")
        let context = accountContext

        let loaded = await Task.detached(priority: .userInitiated) {
            Self.prepareLoadedState(
                from: snapshot,
                legacyURL: legacyURL,
                needsSanitize: needsSanitize,
                unknownAuthor: unknownAuthor,
                context: context,
            )
        }.value
        await didPrepareLoadedState()

        // Nothing suspends from here until the library is published, so a retry never shows a half-loaded library as
        // recovered. The write barrier has to go first: a read-only writer drops what the steps below enqueue.
        clearPersistenceFailure()
        hydratePersistedOutbox(snapshot.pendingMutations)
        // Anything inserted or edited before the load finished (e.g. an "Open in" import) is preserved.
        let locallyEdited = publishLoadedState(loaded)
        recordLegacyOwnerOfCurrentSession()
        let storedBooks = allKnownBooks
        backupExclusionTask = Task { [downloadManager] in await downloadManager.excludeDownloadsFromBackup(of: storedBooks) }

        skippedLegacyRecordCount = loaded.skippedLegacyRecordCount
        skippedPersistedBookCount = snapshot.skippedBookCount
        skippedPersistedBookIds = snapshot.skippedBookIds
        skippedPersistedOutboxCount = snapshot.skippedPendingMutationCount
        if loaded.fromLegacy {
            settingsStore.settings = loaded.legacySettings ?? settingsStore.settings
            settingsStore.didSeedSamples = loaded.legacyDidSeed ?? settingsStore.didSeedSamples
            settingsStore.save()
        }
        let sanitizeSeq = loaded.sanitizedChanges.isEmpty ? nil : writer.upsertBooks(loaded.sanitizedChanges)
        // After the sanitized rows, which do not contain these edits.
        writer.upsertBooks(locallyEdited)
        if loaded.fromLegacy {
            let marks = loaded.bookmarks
            // Merged: replacing the stored history must not drop what was read before the load finished.
            let history = readingState.allPersistedHistory
            let shelves = loaded.shelves
            writer.enqueue { batch in
                marks.forEach { batch.upsertBookmark($0) }
                batch.replaceHistory(history)
                batch.replaceShelves(shelves)
            }
        }
        pruneSampleBooksIfRealLibraryExists()
        guard loaded.fromLegacy || needsSanitize else { return }
        await recordFinishedMigrations(
            writer: writer,
            fromLegacy: loaded.fromLegacy,
            hasSanitizedChanges: !loaded.sanitizedChanges.isEmpty,
            sanitizeSeq: sanitizeSeq,
        )
    }

    /// Sets the one-time markers, each only after the commit it stands for: a legacy marker without the rows would lose
    /// the library for good, and a sanitize marker without them would leave them unsanitized for good. Uses the writer
    /// directly, as `flushPendingWrites()` waits for this very load. A marker left unset repeats its step next launch.
    private func recordFinishedMigrations(
        writer: ShioriPersistenceWriter,
        fromLegacy: Bool,
        hasSanitizedChanges: Bool,
        sanitizeSeq: Int64?,
    ) async {
        // A cancelled load, or a writer that was closed or replaced meanwhile, proves nothing about the database.
        var isStillCurrent: Bool {
            !Task.isCancelled && self.writer === writer && !persistenceLoadFailed
        }
        do {
            if fromLegacy {
                guard !Task.isCancelled else { return }
                try await writer.flush()
            } else if hasSanitizedChanges {
                guard let sanitizeSeq, !Task.isCancelled else { return }
                try await writer.waitForCommit(upTo: sanitizeSeq)
            }
        } catch {
            // The writer keeps the batch queued; if it never lands, the next launch does the step again.
            return
        }
        guard isStillCurrent else { return }
        if fromLegacy {
            defaults?.set(true, forKey: Self.legacyMigratedKey)
        }
        defaults?.set(LibrarySyncPlanner.catalogSchemaVersion, forKey: Self.sanitizedVersionKey)
    }

    /// Merges the stored library with what is in memory and shows the part that belongs to the current session. Nothing is
    /// published before the split, so another account's books never appear, not even briefly. Returns the stored rows
    /// that carry a newer edit from memory.
    private func publishLoadedState(_ loaded: LoadedState) -> [MangaItem] {
        let memory = allKnownBooks
        var rows = loaded.books
        let locallyEdited = overlayUnsentEdits(from: memory, onto: &rows)
        let loadedIds = Set(rows.map(\.id))
        let added = memory.filter { !loadedIds.contains($0.id) }

        catalog.shelves = loaded.shelves
        var partition = loaded.partition
        if added.isEmpty, locallyEdited.isEmpty, accountContext == loaded.context {
            catalog.replaceAll(partition.visible, derived: loaded.derived, snapshot: loaded.snapshot)
        } else {
            partition = LibraryAccountPartition(added + rows, context: accountContext)
            var derived: [String: BookDerived] = [:]
            for book in partition.visible {
                derived[book.id] = loaded.derived[book.id] ?? catalog.derived(for: book)
            }
            catalog.replaceAll(partition.visible, derived: derived)
        }
        setBooksOutsideCatalog(from: partition)

        let newMarks = readingState.allPersistedBookmarks.filter { mark in !loaded.bookmarks.contains { $0.id == mark.id } }
        let newHistory = readingState.allPersistedHistory
        let readBookIds = Set(newHistory.map(\.bookId))
        readingState.load(
            books: partition.visible,
            bookmarks: loaded.bookmarks + newMarks,
            history: newHistory + loaded.history.filter { !readBookIds.contains($0.bookId) },
            visibleBookIds: partition.annotatedBookIds,
        )
        if isRecoveringPersistence {
            persistAdditions(PersistedLibrarySnapshot(books: added, bookmarks: newMarks, history: newHistory))
        }
        return locallyEdited
    }

    /// Writes what was added while the database could not be written, including edits not sent to the server yet.
    private func persistAdditions(_ additions: PersistedLibrarySnapshot) {
        let mutations = pendingRemoteMutations.values.filter { pendingPersistenceSeq[$0.key] == nil && isEditOfThisLaunch($0) }
        let sequence = writer?.enqueue { batch in
            additions.books.forEach { batch.upsertBook($0) }
            additions.bookmarks.forEach { batch.upsertBookmark($0) }
            additions.history.forEach { batch.upsertHistory($0) }
            mutations.forEach { batch.upsertPendingMutation($0) }
        }
        for mutation in mutations {
            pendingPersistenceSeq[mutation.key] = sequence
        }
    }

    private func isEditOfThisLaunch(_ mutation: PendingRemoteMutation) -> Bool {
        lastTouchedSequence[mutation.key] != nil
    }

    /// Migrates / sanitizes / derives off the main actor. `legacyURL` is `nil` once the migration is done.
    private nonisolated static func prepareLoadedState(
        from stored: PersistedLibrarySnapshot,
        legacyURL: URL?,
        needsSanitize: Bool,
        unknownAuthor: String,
        context: LibraryAccountPartition.Context,
    ) -> LoadedState {
        var books = stored.books
        var bookmarks = stored.bookmarks
        var history = stored.history
        var shelves = stored.shelves
        var legacySettings: ReaderSettings?
        var legacyDidSeed: Bool?
        var skippedLegacyRecordCount = 0
        var fromLegacy = false
        var sanitize = needsSanitize

        // One-time migration from the legacy JSON file. Without one, an empty library still keeps its stored
        // shelves, bookmarks and history.
        // Rows that could not be read are still stored, so such a library is not empty.
        if books.isEmpty, stored.skippedBookCount == 0, let state = LegacyLibraryState.read(from: legacyURL) {
            books = state.books
            bookmarks = state.bookmarks
            history = state.history
            shelves = state.shelves.filter { $0.id != "shelf-reading" && $0.id != "shelf-favorites" }
            legacySettings = state.settings
            legacyDidSeed = state.didSeedSamples
            skippedLegacyRecordCount = state.skippedRecordCount
            fromLegacy = true
            sanitize = true
        }

        var changes: [MangaItem] = []
        if sanitize {
            for i in books.indices {
                let cleaned = LibrarySyncPlanner.sanitizeBook(books[i])
                if cleaned != books[i] {
                    books[i] = cleaned
                    changes.append(cleaned)
                }
            }
        }
        // Split *after* the legacy check so a library whose only rows are hidden (explicit-zero sync) or belong to other
        // accounts never re-triggers the legacy JSON migration.
        let partition = LibraryAccountPartition(books, context: context)
        let derived = CatalogComputation.derivedMap(for: partition.visible)
        // First derived snapshot is built here too, so the first frame after load already has groups.
        let snapshot = CatalogComputation.buildSnapshot(
            books: partition.visible,
            derived: derived,
            unknownAuthor: unknownAuthor,
            generation: 0,
        )
        return LoadedState(
            books: books,
            context: context,
            partition: partition,
            derived: derived,
            snapshot: snapshot,
            bookmarks: bookmarks,
            history: history,
            shelves: shelves.isEmpty ? CustomShelf.defaultShelves : shelves,
            sanitizedChanges: fromLegacy ? books : changes,
            legacySettings: legacySettings,
            legacyDidSeed: legacyDidSeed,
            skippedLegacyRecordCount: skippedLegacyRecordCount,
            fromLegacy: fromLegacy,
        )
    }
}
