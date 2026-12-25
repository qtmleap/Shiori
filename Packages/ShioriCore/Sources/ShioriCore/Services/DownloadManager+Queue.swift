import Foundation

/// A download waiting for a free slot. The request is built when it starts, with the credentials valid by then.
struct QueuedDownload {
    let attempt: PersistedDownloadAttempt
    let makeRequest: @MainActor () throws -> URLRequest
}

/// A downloaded file waiting to be validated and re-compressed.
struct PendingProcessingItem {
    let file: StagedDownload
    let attempt: DownloadAttempt
    let throttleKey: Int
}

extension DownloadManager {
    // MARK: - Queues

    /// `true` from the request until the file is in place, also while the book waits in a queue.
    func isTransferInFlight(bookId: String) -> Bool {
        activeTasks[bookId] != nil || activeCompressionTasks[bookId] != nil
            || pendingQueue.contains { $0.attempt.bookId == bookId }
            || processingQueue.contains { $0.attempt.bookId == bookId }
    }

    /// Call after anything left a queue or slot.
    func continueQueues() {
        startQueuedDownloads()
        startQueuedProcessing()
        refreshActiveDownloadCount()
        completeBackgroundEventsIfIdle()
    }

    func startQueuedDownloads() {
        guard hasReconciledSurvivors else { return }
        while activeTasks.count < Self.maxConcurrentDownloads, !pendingQueue.isEmpty {
            let queued = pendingQueue.removeFirst()
            let bookId = queued.attempt.bookId
            do {
                let task = try downloadSession.downloadTask(with: queued.makeRequest())
                task.taskDescription = BackgroundTaskMetadata(queued.attempt).taskDescription
                // On disk before the system may continue it without us.
                ledger.begin(queued.attempt)
                activeTasks[bookId] = task
                taskToAttempt[task.taskIdentifier] = queued.attempt.attempt
                task.resume()
            } catch {
                finishFailure(bookId: bookId, error: error)
            }
        }
        refreshActiveDownloadCount()
    }

    func startQueuedProcessing() {
        while activeCompressionTasks.count < Self.maxConcurrentProcessing, !processingQueue.isEmpty {
            startProcessing(processingQueue.removeFirst())
        }
        refreshActiveDownloadCount()
    }

    // MARK: - Cancelling

    func removeFromQueues(bookIds: Set<String>) {
        pendingQueue.removeAll { bookIds.contains($0.attempt.bookId) }
        for item in processingQueue where bookIds.contains(item.attempt.bookId) {
            try? FileManager.default.removeItem(at: item.file.url)
        }
        processingQueue.removeAll { bookIds.contains($0.attempt.bookId) }
    }

    /// Cancels every queued and running download. Without tombstones the attempts are merely forgotten, which is enough
    /// when the whole ledger goes away.
    public func cancelAllDownloads(recordTombstones: Bool = true) {
        let bookIds = Set(attempts.keys).union(ledger.activeAttempts.map(\.bookId))
        // Emptied first so that no cancellation starts the next download.
        removeFromQueues(bookIds: bookIds)
        for bookId in bookIds { cancelDownload(bookId: bookId, recordTombstone: recordTombstones) }
    }

    /// Cancels the downloads of every other account and from now on accepts only those of `scope` (`nil` = none), also
    /// when they belong to transfers of an earlier launch.
    func cancelDownloads(notMatchingScope scope: JellyfinLibraryScope?) {
        acceptedScope = .some(scope)
        let known = Array(attempts.values) + ledger.activeAttempts
        let rejected = Set(known.filter { !$0.belongs(to: scope) }.map(\.bookId))
        removeFromQueues(bookIds: rejected)
        for bookId in rejected { cancelDownload(bookId: bookId) }
    }

    /// Cancels all transfers and deletes every downloaded and imported file. Throws when something could not be deleted.
    public func wipeAllDownloadsAndState() async throws {
        let processing = Array(activeCompressionTasks.values)
        cancelAllDownloads()
        if isSessionCreated {
            for task in await downloadSession.allTasks { task.cancel() }
        }
        // Their temporary files are gone afterwards.
        for task in processing { await task.value }
        try ledger.eraseAll()
        try FileManager.default.eraseContents(of: StagedDownload.directory)
        try FileManager.default.eraseContents(of: booksDirectory)

        localMutationGeneration &+= 1
        applyFileNames([])
        localFilesRevision &+= 1
        downloadedBytes = 0
        expectedFileNameById.removeAll()
        lastAppliedQualityById.removeAll()
        for progress in progressById.values {
            progress.lastErrorMessage = nil
            progress.set(.notDownloaded)
        }
    }

    // MARK: - Relaunch

    /// Takes over the transfers the system continued while the app was not running, then admits new downloads. Tasks
    /// that were cancelled, superseded or belong to another account are cancelled instead.
    func reconcile(survivors: [URLSessionDownloadTask]) {
        for task in survivors {
            guard let metadata = BackgroundTaskMetadata(taskDescription: task.taskDescription),
                  let attempt = adoptAttempt(metadata)
            else {
                task.cancel()
                continue
            }
            // Its result is already on the way through `delegateEvents`.
            guard task.state != .completed, !isTransferInFlight(bookId: attempt.bookId) else { continue }
            activeTasks[attempt.bookId] = task
            taskToAttempt[task.taskIdentifier] = attempt
        }
        hasReconciledSurvivors = true
        continueQueues()
    }

    /// The attempt a task of an earlier launch belongs to, if it is still wanted.
    func adoptAttempt(_ metadata: BackgroundTaskMetadata) -> DownloadAttempt? {
        guard let persisted = ledger.currentAttempt(bookId: metadata.bookId, token: metadata.token) else { return nil }
        if let current = attempts[metadata.bookId] {
            return current.token == metadata.token ? current.attempt : nil
        }
        if let acceptedScope, !persisted.belongs(to: acceptedScope) {
            ledger.cancel(bookId: metadata.bookId)
            return nil
        }
        attempts[metadata.bookId] = persisted
        progress(for: metadata.bookId).set(.downloading(progress: 0.0))
        return persisted.attempt
    }

    // MARK: - Background Events

    /// Stores the system's completion handler (`application(_:handleEventsForBackgroundURLSession:completionHandler:)`).
    /// It is called once, after every finished transfer was processed and saved.
    public func registerBackgroundSessionCompletionHandler(
        identifier: String,
        completionHandler: @escaping @MainActor () -> Void,
    ) {
        guard identifier == Self.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        backgroundCompletionHandlers.append(completionHandler)
        completeBackgroundEventsIfIdle()
    }

    func completeBackgroundEventsIfIdle() {
        guard didFinishBackgroundEvents, !backgroundCompletionHandlers.isEmpty,
              activeCompressionTasks.isEmpty, processingQueue.isEmpty, pendingBackgroundFinalizations == 0 else { return }
        didFinishBackgroundEvents = false
        let handlers = backgroundCompletionHandlers
        backgroundCompletionHandlers.removeAll()
        for handler in handlers { handler() }
    }
}
