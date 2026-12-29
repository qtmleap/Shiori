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

    /// Queues any number of downloads in the given order, with a single write of the ledger. Books that are already queued,
    /// downloading or being processed are skipped. `onComplete` is not called for cancelled downloads.
    public func startDownloads(
        items: [MangaItem],
        jellyfinClient: JellyfinClient,
        quality: DownloadQuality = .original,
        onComplete: @escaping (_ bookId: String, _ result: Result<URL, Error>) -> Void = { _, _ in },
    ) {
        let scope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:))
        let now = Date()
        var inFlight = bookIdsInFlight
        var accepted: [PersistedDownloadAttempt] = []
        var invalidIds: [String] = []
        for item in items {
            // Also records the name of the book's current file.
            _ = progress(for: item)
            // The file is named after the ID.
            guard let jfItemId = item.jellyfinItemId, (item.id as NSString).lastPathComponent == item.id, item.id != ".." else {
                invalidIds.append(item.id)
                continue
            }
            guard inFlight.insert(item.id).inserted else { continue }
            forgetSystemCancellations(of: item.id)
            completionHandlers[item.id] = { onComplete(item.id, $0) }
            accepted.append(PersistedDownloadAttempt(
                bookId: item.id,
                scope: scope,
                quality: quality,
                // A relaunch restores the order by date.
                createdAt: now.addingTimeInterval(Double(accepted.count) * 0.000_01),
                jellyfinItemId: jfItemId,
                phase: .queued,
            ))
        }
        if !accepted.isEmpty {
            // A stale signal must not complete the events of a later background launch.
            if backgroundCompletionHandlers.isEmpty {
                didFinishBackgroundEvents = false
            }
            enqueue(accepted, with: jellyfinClient)
            refreshActiveDownloadCount()
            startQueuedDownloads()
        }
        for bookId in invalidIds {
            onComplete(bookId, .failure(JellyfinError.invalidURL))
            onDownloadFailed?(bookId, JellyfinError.invalidURL)
        }
    }

    /// Makes the attempts the current ones of their books. Call `startQueuedDownloads()` afterwards.
    func enqueue(_ attempts: [PersistedDownloadAttempt], with jellyfinClient: JellyfinClient) {
        guard !attempts.isEmpty else { return }
        let scope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:))
        attempts.forEach(beginAttempt)
        // On disk before they wait: the app may be terminated long before their turn.
        ledger.enqueue(attempts)
        pendingQueue += attempts.map { attempt in
            QueuedDownload(attempt: attempt) {
                guard jellyfinClient.session.map(JellyfinLibraryScope.init(session:)) == scope else {
                    throw JellyfinSnapshotError.sessionChanged
                }
                guard let itemId = attempt.jellyfinItemId else { throw JellyfinError.invalidURL }
                return try jellyfinClient.downloadURLRequest(for: itemId)
            }
        }
    }

    private var bookIdsInFlight: Set<String> {
        Set(activeTasks.keys).union(activeCompressionTasks.keys)
            .union(pendingQueue.map(\.attempt.bookId))
            .union(processingQueue.map(\.attempt.bookId))
    }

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
            let pendingResume = pendingResumeDataByBookId.removeValue(forKey: bookId)
            do {
                // Also when resuming: it fails if the account changed in the meantime.
                let request = try queued.makeRequest()
                let resumeData = pendingResume.flatMap { reusableData(of: $0, for: request) }
                let task = createDownloadTask(request: request, resumeData: resumeData)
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

    /// A resumed transfer repeats the address and headers of the cancelled one, so its login and origin must be those of
    /// `request`, which is sent instead whenever that cannot be verified.
    private func reusableData(of pending: PendingResumeData, for request: URLRequest) -> Data? {
        guard !pending.data.isEmpty, resumingClient?.isAuthenticationExpired != true,
              let token = pending.accessToken, !token.isEmpty, token == resumingClient?.accessToken,
              SameOriginPolicy.isSameOrigin(pending.requestURL, request.url) else { return nil }
        return pending.data
    }

    private func createDownloadTask(request: URLRequest, resumeData: Data?) -> URLSessionDownloadTask {
        if let makeDownloadTask {
            return makeDownloadTask(downloadSession, request, resumeData)
        }
        if let resumeData {
            return downloadSession.downloadTask(withResumeData: resumeData)
        }
        return downloadSession.downloadTask(with: request)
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
        cancelDownloads(bookIds: bookIds, recordTombstones: recordTombstones)
    }

    /// Cancels the downloads of any number of books. The ledger is written once, and nothing waiting starts before all of
    /// them have ended.
    public func cancelDownloads(bookIds: Set<String>) {
        cancelDownloads(bookIds: bookIds, recordTombstones: true)
    }

    func cancelDownloads(bookIds: Set<String>, recordTombstones: Bool) {
        guard !bookIds.isEmpty else { return }
        explicitlyCancelledTokens.formUnion(bookIds.compactMap { attempts[$0]?.token })
        for attempt in ledger.cancel(bookIds: bookIds, recordTombstones: recordTombstones) {
            explicitlyCancelledTokens.insert(attempt.token)
            // Processing cleans up after itself; a file of an earlier launch may not have been taken up yet.
            guard case let .staged(fileName) = attempt.phase, activeCompressionTasks[attempt.bookId] == nil else { continue }
            try? FileManager.default.removeItem(at: StagedDownload.directory.appendingPathComponent(fileName))
        }
        removeFromQueues(bookIds: bookIds)
        for bookId in bookIds {
            advanceGeneration(of: bookId)
            attempts.removeValue(forKey: bookId)
            forgetSystemCancellations(of: bookId)
            if let task = activeTasks.removeValue(forKey: bookId) {
                taskToAttempt.removeValue(forKey: task.taskIdentifier)
                progressThrottle.clear(taskId: task.taskIdentifier)
                task.cancel()
            }
            activeCompressionTasks.removeValue(forKey: bookId)?.cancel()
            completionHandlers.removeValue(forKey: bookId)
            restoreLocalState(bookId: bookId)
        }
        continueQueues()
    }

    /// Cancels the downloads of every other account and from now on accepts only those of `scope` (`nil` = none), also
    /// when they belong to transfers of an earlier launch.
    func cancelDownloads(notMatchingScope scope: JellyfinLibraryScope?) {
        acceptedScope = .some(scope)
        let known = Array(attempts.values) + ledger.activeAttempts
        cancelDownloads(bookIds: Set(known.filter { !$0.belongs(to: scope) }.map(\.bookId)))
    }

    /// Cancels all transfers and deletes every downloaded and imported file. Throws when something could not be deleted.
    public func wipeAllDownloadsAndState() async throws {
        let processing = Array(activeCompressionTasks.values)
        cancelAllDownloads()
        if isSessionCreated {
            for task in await downloadSession.allTasks {
                task.cancel()
            }
        }
        // Their temporary files are gone afterwards.
        for task in processing {
            await task.value
        }
        try ledger.eraseAll()
        try FileManager.default.eraseContents(of: StagedDownload.directory)
        try FileManager.default.eraseContents(of: booksDirectory)

        localMutationGeneration &+= 1
        applyFileNames([])
        localFilesRevision &+= 1
        downloadedBytes = 0
        expectedFileNameById.removeAll()
        lastAppliedQualityById.removeAll()
        pendingResumeDataByBookId.removeAll()
        systemCancellationRequeueCounts.removeAll()
        explicitlyCancelledTokens.removeAll()
        for progress in progressById.values {
            progress.lastErrorMessage = nil
            progress.set(.notDownloaded)
        }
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
        guard didFinishBackgroundEvents, hasReconciledSurvivors, !backgroundCompletionHandlers.isEmpty,
              activeCompressionTasks.isEmpty, processingQueue.isEmpty, pendingBackgroundFinalizations == 0 else { return }
        didFinishBackgroundEvents = false
        let handlers = backgroundCompletionHandlers
        backgroundCompletionHandlers.removeAll()
        for handler in handlers {
            handler()
        }
    }
}
