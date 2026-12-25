import Foundation

/// Continues the downloads of an earlier launch: the system kept its transfers running, everything else is in the ledger.
extension DownloadManager {
    // MARK: - Running Transfers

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
        // An attempt in any other phase has no transfer, or its transfer has already delivered the file.
        guard let persisted = ledger.currentAttempt(bookId: metadata.bookId, token: metadata.token),
              persisted.phase == .transferring else { return nil }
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

    // MARK: - Waiting Downloads

    /// Takes up the downloads of the signed-in account that were waiting for a slot or for their processing when the app
    /// ended, in the order they were requested. Does nothing for those already taken up, so it can be called again.
    ///
    /// Without a login they stay in the ledger: it may merely not be readable yet (device locked since its restart).
    func resumeWaitingDownloads(with jellyfinClient: JellyfinClient) {
        guard let scope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:)) else { return }
        let waiting = ledger.activeAttempts
            .filter { $0.phase != .transferring && attempts[$0.bookId] == nil && $0.belongs(to: scope) }
            .sorted { $0.createdAt < $1.createdAt }
        for attempt in waiting {
            switch attempt.phase {
                case let .staged(fileName) where resumeProcessing(of: attempt, fileName: fileName):
                    break
                case .queued, .staged:
                    // A staged file can be gone when the app ended right after installing it.
                    enqueue(attempt.requeued(), with: jellyfinClient)
                case .transferring:
                    break
            }
        }
        guard !waiting.isEmpty else { return }
        continueQueues()
    }

    /// Returns `false` when the file is gone.
    private func resumeProcessing(of attempt: PersistedDownloadAttempt, fileName: String) -> Bool {
        let url = StagedDownload.directory.appendingPathComponent((fileName as NSString).lastPathComponent)
        let size = DownloadValidator.byteCount(of: url)
        guard size > 0 else { return false }
        beginAttempt(attempt)
        processingQueue.append(PendingProcessingItem(
            file: StagedDownload(url: url, size: size),
            attempt: attempt.attempt,
            // Negative like those of other processing items, but far away from any task identifier.
            throttleKey: attempt.token.hashValue | .min,
        ))
        return true
    }

    // MARK: - Leftover Files

    /// Files in `StagedDownload.directory` that no attempt refers to: the app ended while they were being processed, or
    /// before their arrival was recorded.
    nonisolated static func orphanedStagedFiles(
        among names: [String],
        attempts: [PersistedDownloadAttempt],
    ) -> [String] {
        let wanted = Set(attempts.compactMap { attempt -> String? in
            guard case let .staged(fileName) = attempt.phase else { return nil }
            return fileName
        })
        return names.filter { !wanted.contains($0) }
    }

    /// Only for the process's single owner of the directory, and before its session exists, which would add new files.
    func removeOrphanedStagedFiles() {
        let directory = StagedDownload.directory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        Self.removeInBackground(Self.orphanedStagedFiles(among: names, attempts: ledger.activeAttempts)
            .map(directory.appendingPathComponent))
    }
}
