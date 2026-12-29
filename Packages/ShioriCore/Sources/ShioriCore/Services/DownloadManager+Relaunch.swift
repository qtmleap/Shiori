import Foundation

/// Continues the downloads of an earlier launch: the system kept its transfers running, everything else is in the ledger.
extension DownloadManager {
    // MARK: - Running Transfers

    /// Takes over the transfers the system continued while the app was not running, recovers those it does not know, then
    /// admits new downloads. Tasks that were cancelled, superseded or belong to another account are cancelled instead.
    func reconcile(survivors: [URLSessionDownloadTask]) {
        var awaited: Set<UUID> = []
        for task in survivors {
            guard let metadata = BackgroundTaskMetadata(taskDescription: task.taskDescription),
                  let attempt = adoptAttempt(metadata)
            else {
                task.cancel()
                continue
            }
            guard task.state != .completed else {
                // Its result is already on the way through `delegateEvents`.
                awaited.insert(attempt.token)
                continue
            }
            guard !isTransferInFlight(bookId: attempt.bookId) else { continue }
            activeTasks[attempt.bookId] = task
            taskToAttempt[task.taskIdentifier] = attempt
        }
        recoverInterruptedTransfers(except: didFinishBackgroundEvents ? [] : awaited)
        hasReconciledSurvivors = true
        continueQueues()
    }

    /// Continues the attempts recorded as transfers that no task belongs to. If the app ended between moving the file and
    /// recording it, the file is processed now; otherwise the book is requested again. `awaited`: tokens of finished tasks
    /// whose result is still to be delivered.
    func recoverInterruptedTransfers(except awaited: Set<UUID> = []) {
        let lost = ledger.activeAttempts.filter {
            $0.phase == .transferring && !ledger.isCancelled($0.token) && activeTasks[$0.bookId] == nil
        }
        guard !lost.isEmpty else { return }
        let names = Self.stagedFileNames()
        var rejected: Set<String> = []
        var requeued: [PersistedDownloadAttempt] = []
        for attempt in lost {
            if let acceptedScope, !attempt.belongs(to: acceptedScope) {
                rejected.insert(attempt.bookId)
                continue
            }
            let files = Self.stagedFiles(of: attempt.token, among: names)
            if let fileName = files.first(where: { resumeProcessing(of: attempt, fileName: $0) }) {
                ledger.stage(bookId: attempt.bookId, token: attempt.token, fileName: fileName)
            } else if !awaited.contains(attempt.token) {
                // It may have been adopted for an event that arrived earlier.
                attempts[attempt.bookId] = nil
                requeued.append(attempt.requeued())
            }
        }
        ledger.enqueue(requeued)
        cancelDownloads(bookIds: rejected)
        if let resumingClient {
            resumeWaitingDownloads(with: resumingClient)
        }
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

    // MARK: - Transfers Cancelled by the System

    /// Repeats a download whose transfer the system cancelled, e.g. because the user force-quit the app: right away when
    /// signed in, otherwise after the next login. Whoever waits for its result still gets it.
    ///
    /// Returns `false` when it was repeated too often in this launch. The caller then has to end the attempt.
    func requeueSystemCancelledAttempt(
        _ persisted: PersistedDownloadAttempt,
        task: DownloadTaskReference,
        resumeData: Data?,
    ) -> Bool {
        let bookId = persisted.bookId
        if let acceptedScope, !persisted.belongs(to: acceptedScope) {
            cancelDownloads(bookIds: [bookId])
            return true
        }
        let count = systemCancellationRequeueCounts[bookId, default: 0]
        guard count < Self.maxSystemCancellationRequeues else { return false }
        systemCancellationRequeueCounts[bookId] = count + 1
        // `resumeWaitingDownloads(with:)` only takes up books without a current attempt.
        attempts[bookId] = nil
        ledger.enqueue(persisted.requeued())
        if let resumeData, !resumeData.isEmpty {
            pendingResumeDataByBookId[bookId] = PendingResumeData(
                data: resumeData,
                accessToken: task.accessToken,
                requestURL: task.requestURL,
            )
        }
        progress(for: bookId).set(.downloading(progress: 0.0))
        if let resumingClient {
            resumeWaitingDownloads(with: resumingClient)
        }
        continueQueues()
        return true
    }

    /// Call when the download ends or is requested anew.
    func forgetSystemCancellations(of bookId: String) {
        pendingResumeDataByBookId[bookId] = nil
        systemCancellationRequeueCounts[bookId] = nil
    }

    // MARK: - Waiting Downloads

    /// Takes up the downloads of the signed-in account that were waiting for a slot or for their processing when the app
    /// ended, in the order they were requested. Does nothing for those already taken up, so it can be called again.
    ///
    /// Without a login they stay in the ledger: it may merely not be readable yet (device locked since its restart).
    func resumeWaitingDownloads(with jellyfinClient: JellyfinClient) {
        resumingClient = jellyfinClient
        guard let scope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:)) else { return }
        let waiting = ledger.activeAttempts
            .filter { $0.phase != .transferring && attempts[$0.bookId] == nil && $0.belongs(to: scope) }
            .sorted { $0.createdAt < $1.createdAt }
        var requeued: [PersistedDownloadAttempt] = []
        for attempt in waiting {
            switch attempt.phase {
                case let .staged(fileName) where resumeProcessing(of: attempt, fileName: fileName):
                    break
                case .queued, .staged:
                    // A staged file can be gone when the app ended right after installing it.
                    requeued.append(attempt.requeued())
                case .transferring:
                    break
            }
        }
        guard !waiting.isEmpty else { return }
        enqueue(requeued, with: jellyfinClient)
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

    nonisolated static func stagedFileNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: StagedDownload.directory.path)) ?? []
    }

    /// Files an attempt's transfer delivered. More than one when the system delivered it again after a relaunch.
    nonisolated static func stagedFiles(of token: UUID, among names: [String]) -> [String] {
        let prefix = StagedDownload.namePrefix(for: token)
        return names.filter { $0.hasPrefix(prefix) }
    }

    /// Files in `StagedDownload.directory` that no attempt needs: the app ended while they were being processed, or their
    /// attempt is over. The file of a transfer whose arrival was not recorded any more is still wanted.
    nonisolated static func orphanedStagedFiles(
        among names: [String],
        attempts: [PersistedDownloadAttempt],
    ) -> [String] {
        let wanted = Set(attempts.flatMap { attempt -> [String] in
            switch attempt.phase {
                case .queued: []
                case .transferring: stagedFiles(of: attempt.token, among: names)
                case let .staged(fileName): [fileName]
            }
        })
        return names.filter { !wanted.contains($0) }
    }

    /// Only for the process's single owner of the directory, and before its session exists, which would add new files.
    func removeOrphanedStagedFiles() {
        let directory = StagedDownload.directory
        Self.removeInBackground(Self.orphanedStagedFiles(among: Self.stagedFileNames(), attempts: ledger.activeAttempts)
            .map(directory.appendingPathComponent))
    }
}
