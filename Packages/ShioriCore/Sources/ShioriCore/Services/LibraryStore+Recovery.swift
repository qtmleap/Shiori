import Foundation
import SwiftData

/// Reopening, resetting and erasing the database. Only one of these runs at a time, and the database files are touched
/// only after every write has finished and the old container was released.
extension LibraryStore {
    /// Whether an unreadable database may be replaced by an empty one. Never offered for a database this version merely
    /// cannot convert, because its data is still intact.
    public var canOfferStoreReset: Bool {
        persistenceLoadFailed && persistenceFailureKind == .unreadableStore
    }

    static var defaultCorruptedStoreBackupsDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Shiori/CorruptedStoreBackups", isDirectory: true)
    }

    #if DEBUG
    /// Keeps the backups of UI tests out of Application Support.
    public func setCorruptedStoreBackupsDirectoryForTesting(_ directory: URL) {
        corruptedStoreBackupsDirectory = directory
    }
    #endif

    // MARK: - State

    func markPersistenceFailed(_ error: any Error) {
        persistenceLoadFailed = true
        persistenceLoadErrorMessage = error.localizedDescription
        persistenceFailureKind = PersistenceFailureKind(error, storeURL: storeSpec.storeURL)
        writer?.isReadOnly = true
    }

    func clearPersistenceFailure() {
        persistenceLoadFailed = false
        persistenceLoadErrorMessage = nil
        persistenceFailureKind = nil
        writer?.isReadOnly = false
    }

    /// The unusable rows are gone with the old database.
    private func forgetSkippedPersistedRows() {
        skippedPersistedBookCount = 0
        skippedPersistedBookIds.removeAll()
        skippedPersistedOutboxCount = 0
    }

    private func openStore() throws {
        let container = try ShioriPersistenceSchema.makeContainer(spec: storeSpec)
        dataStore = ShioriSwiftDataStore(container: container)
        writer = ShioriPersistenceWriter(container: container)
        observeWriteOutcomes()
    }

    /// Returns once nothing uses the database any more; both properties are `nil` afterwards.
    private func closeStore() async {
        await writer?.quiesceAndShutdown()
        writer = nil
        dataStore = nil
        // The writes it complained about were dropped.
        persistenceWriteError = nil
        // Sequence numbers of the closed writer.
        pendingPersistenceSeq.removeAll()
    }

    private func cancelLibraryWork() async {
        loadTask?.cancel()
        optimizationTask?.cancel()
        _ = await optimizationTask?.value
        activeOutboxFlush?.task.cancel()
        resetOutboxBackoff()
        for task in progressPushDelayTasks.values {
            task.cancel()
        }
        progressPushDelayTasks.removeAll()
        catalog.cancelRevalidation()
    }

    // MARK: - Retry

    /// Tries to load the library again after a failed launch. Returns whether it is available now.
    public func retryLoadPersistedState() async -> Bool {
        guard !isRecoveringPersistence else { return false }
        guard persistenceLoadFailed else { return true }
        isRecoveringPersistence = true
        defer { isRecoveringPersistence = false }
        if writer == nil {
            do {
                try openStore()
            } catch {
                markPersistenceFailed(error)
                return false
            }
        }
        await loadPersistedState()
        return !persistenceLoadFailed
    }

    // MARK: - Reset

    /// Replaces an unreadable database by an empty one. The old files are kept under Application Support.
    public func resetCorruptedPersistentStore() async throws {
        guard !isRecoveringPersistence else { throw PersistenceRecoveryError.busy }
        guard canOfferStoreReset else { throw PersistenceRecoveryError.resetNotAllowed }
        isRecoveringPersistence = true
        defer { isRecoveringPersistence = false }
        downloadManager.cancelAllDownloads()
        await cancelLibraryWork()
        await closeStore()
        if let storeURL = storeSpec.storeURL {
            var files = PersistentStoreFiles(storeURL: storeURL)
            if let moveStoreFile {
                files.move = moveStoreFile
            }
            _ = try files.backUp(into: corruptedStoreBackupsDirectory)
        }
        do {
            try openStore()
        } catch {
            markPersistenceFailed(error)
            throw error
        }
        clearPersistenceFailure()
        forgetSkippedPersistedRows()
        hasHydratedOutbox = true
        catalog.isLoaded = true
        // Whatever was added since the failed launch exists in memory only. One transaction, so that no edit is ever
        // stored without its book.
        let books = allKnownBooks
        let (bookmarks, history) = (readingState.allPersistedBookmarks, readingState.allPersistedHistory)
        let (shelves, mutations) = (catalog.shelves, pendingRemoteMutations.values)
        let sequence = writer?.enqueue { batch in
            books.forEach { batch.upsertBook($0) }
            bookmarks.forEach { batch.upsertBookmark($0) }
            history.forEach { batch.upsertHistory($0) }
            batch.replaceShelves(shelves)
            mutations.forEach { batch.upsertPendingMutation($0) }
        }
        // None of them may be sent before it is on disk.
        for mutation in mutations {
            pendingPersistenceSeq[mutation.key] = sequence
        }
        catalog.scheduleRevalidate()
    }

    // MARK: - Emergency Erasure

    /// Erases the library of **every** account and all local books, together with their files, annotations, caches,
    /// transfers and the login. For users who can no longer authenticate.
    ///
    /// Throws when anything could not be erased. The app lock must then stay enabled; calling this again continues.
    public func performEmergencyLockReset() async throws {
        guard !isRecoveringPersistence else { throw PersistenceRecoveryError.busy }
        isRecoveringPersistence = true
        isErasingLibrary = true
        erasureGeneration += 1
        do {
            try await eraseEverything()
            isErasingLibrary = false
            isRecoveringPersistence = false
        } catch {
            isErasingLibrary = false
            isRecoveringPersistence = false
            if writer == nil {
                do { try openStore() } catch { markPersistenceFailed(error) }
            }
            // The session may be gone already: do not leave its books on screen.
            publishBooks(allKnownBooks)
            activeSessionRevision += 1
            throw error
        }
    }

    private func eraseEverything() async throws {
        await cancelLibraryWork()
        _ = await loadTask?.value
        // Their files would otherwise appear after the directory was emptied.
        for task in runningImports.values {
            await task.value
        }
        try await downloadManager.wipeAllDownloadsAndState()

        try jellyfinClient.signOutErasingCredentials()
        offlineScopePolicy = .nobody
        legacyVerifiedOwners = [:]

        await closeStore()
        if let storeURL = storeSpec.storeURL {
            try PersistentStoreFiles(storeURL: storeURL).erase()
        }
        try Self.removeIfPresent(corruptedStoreBackupsDirectory)
        try openStore()

        if let legacyStateURL {
            try Self.removeIfPresent(legacyStateURL)
        }
        defaults?.set(true, forKey: Self.legacyMigratedKey)
        try sharedCaches.eraseAll()
        clearMemoryAfterErasure()
    }

    private func clearMemoryAfterErasure() {
        setBooksOutsideCatalog(from: LibraryAccountPartition([], context: accountContext))
        catalog.replaceAll([], rebuildSynchronously: true)
        catalog.shelves = CustomShelf.defaultShelves
        catalog.lastSyncMessage = nil
        readingState.load(books: [], bookmarks: [], history: [], visibleBookIds: [])
        lastActiveBookId = nil
        lastJellyfinSyncOutcome = nil
        optimizationItems = []
        activeOptimizationQuality = nil
        clearOutboxState()
        clearPersistenceFailure()
        forgetSkippedPersistedRows()
        hasHydratedOutbox = true
        catalog.isLoaded = true
        activeSessionRevision += 1
    }

    private static func removeIfPresent(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
