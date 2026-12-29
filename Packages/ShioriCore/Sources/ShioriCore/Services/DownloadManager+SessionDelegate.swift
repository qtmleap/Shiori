import Foundation

/// A committed download.
public struct DownloadCompletionResult: Sendable, Equatable {
    public let bookId: String
    public let localURL: URL
    /// What was actually done to the file, not what was asked for.
    public let appliedQuality: DownloadQuality
    /// The account it was downloaded with.
    public let serverId: String?
    public let userId: String?

    public init(bookId: String, localURL: URL, appliedQuality: DownloadQuality, serverId: String?, userId: String?) {
        self.bookId = bookId
        self.localURL = localURL
        self.appliedQuality = appliedQuality
        self.serverId = serverId
        self.userId = userId
    }
}

/// Outcome of a download as the user sees it: `completed` once the book can be opened.
public enum BookDownloadEvent: Sendable, Equatable {
    case completed(bookId: String, localURL: URL)
    case failed(bookId: String, message: String)
}

/// Identifies the task of a delegate callback. After a relaunch the description is all there is.
struct DownloadTaskReference: Sendable {
    let taskId: Int
    let taskDescription: String?
    /// The login the request was sent with. In memory only.
    let accessToken: String?
    /// The address the request was first sent to.
    let requestURL: URL?

    init(taskId: Int, taskDescription: String?, accessToken: String? = nil, requestURL: URL? = nil) {
        self.taskId = taskId
        self.taskDescription = taskDescription
        self.accessToken = accessToken
        self.requestURL = requestURL
    }

    init(_ task: URLSessionTask) {
        self.init(
            taskId: task.taskIdentifier,
            taskDescription: task.taskDescription,
            accessToken: JellyfinClient.accessToken(
                inAuthorizationHeader: task.originalRequest?.value(forHTTPHeaderField: "Authorization"),
            ),
            requestURL: task.originalRequest?.url,
        )
    }
}

enum DownloadDelegateEvent: Sendable {
    case progress(DownloadTaskReference, fraction: Double)
    case finished(DownloadTaskReference, Result<StagedDownload, Error>)
    case failed(DownloadTaskReference, Error)
    /// The transfers the system knows of after a relaunch, behind the events that were already waiting.
    case survivorsListed([URLSessionDownloadTask])
    case backgroundEventsFinished
}

extension DownloadManager {
    // MARK: - Delegate Events (main actor, in order)

    func handle(_ event: DownloadDelegateEvent) {
        switch event {
            case let .progress(task, fraction):
                handleProgress(task, fraction: fraction)
            case let .finished(task, staged):
                handleFinished(task, staged: staged)
            case let .failed(task, error):
                handleFailed(task, error: error)
            case let .survivorsListed(tasks):
                reconcile(survivors: tasks)
            case .backgroundEventsFinished:
                didFinishBackgroundEvents = true
                // Whatever has not arrived by now never will. Before the reconciliation it is too early to tell.
                if hasReconciledSurvivors {
                    recoverInterruptedTransfers()
                }
                completeBackgroundEventsIfIdle()
        }
    }

    private func isCurrent(_ attempt: DownloadAttempt) -> Bool {
        attempts[attempt.bookId]?.token == attempt.token && !ledger.isCancelled(attempt.token)
    }

    /// The attempt a callback belongs to; `nil` when it was cancelled or superseded. Callbacks can arrive before
    /// `reconcile(survivors:)` ran, so unknown tasks are looked up in the ledger.
    private func currentAttempt(of task: DownloadTaskReference) -> DownloadAttempt? {
        if let attempt = taskToAttempt[task.taskId] {
            return isCurrent(attempt) ? attempt : nil
        }
        return BackgroundTaskMetadata(taskDescription: task.taskDescription).flatMap(adoptAttempt)
    }

    /// Detaches the finished task from its attempt.
    private func claimAttempt(_ task: DownloadTaskReference) -> DownloadAttempt? {
        progressThrottle.clear(taskId: task.taskId)
        let attempt = currentAttempt(of: task)
        taskToAttempt.removeValue(forKey: task.taskId)
        if let attempt {
            activeTasks.removeValue(forKey: attempt.bookId)
        }
        return attempt
    }

    private func handleProgress(_ task: DownloadTaskReference, fraction: Double) {
        guard let attempt = currentAttempt(of: task) else { return }
        let quality = attempts[attempt.bookId]?.quality ?? .original
        progressById[attempt.bookId]?.set(.downloading(progress: quality == .original ? fraction : fraction * 0.85))
    }

    private func handleFinished(_ task: DownloadTaskReference, staged: Result<StagedDownload, Error>) {
        guard let attempt = claimAttempt(task) else {
            // Unless it was found on disk and taken up before this event was handled.
            if case let .success(file) = staged, !ledger.isStaged(file.url.lastPathComponent) {
                try? FileManager.default.removeItem(at: file.url)
            }
            return
        }
        switch staged {
            case let .success(file):
                ledger.stage(bookId: attempt.bookId, token: attempt.token, fileName: file.url.lastPathComponent)
                processingQueue.append(PendingProcessingItem(
                    file: file,
                    attempt: attempt,
                    throttleKey: -abs(task.taskId + 1),
                ))
                continueQueues()
            case let .failure(error):
                // First, so that whoever is told about the failure already knows the reason.
                if error as? DownloadValidationError == .httpStatus(401), let accessToken = task.accessToken {
                    onAuthenticationRefused?(accessToken)
                }
                finishFailure(bookId: attempt.bookId, error: error)
        }
    }

    private func handleFailed(_ task: DownloadTaskReference, error: Error) {
        guard let attempt = claimAttempt(task) else { return }
        let wasExplicitlyCancelled = explicitlyCancelledTokens.contains(attempt.token) || ledger.isCancelled(attempt.token)
        if Self.isSystemCancellation(error, wasExplicitlyCancelled: wasExplicitlyCancelled),
           let persisted = attempts[attempt.bookId],
           requeueSystemCancelledAttempt(persisted, task: task, resumeData: Self.resumeData(from: error))
        {
            return
        }
        finishFailure(bookId: attempt.bookId, error: error)
    }

    /// Whether the system ended the transfer on its own: the user force-quit the app, disabled background updates, or
    /// resources ran out (`NSURLErrorBackgroundTaskCancelledReasonKey`, which is not always present).
    nonisolated static func isSystemCancellation(_ error: Error, wasExplicitlyCancelled: Bool) -> Bool {
        let nsError = error as NSError
        return !wasExplicitlyCancelled && nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    nonisolated static func resumeData(from error: Error) -> Data? {
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        return data?.isEmpty == false ? data : nil
    }

    // MARK: - Processing

    /// Validates (and optionally re-compresses) off the main thread before the destination is touched.
    func startProcessing(_ item: PendingProcessingItem) {
        let (attempt, throttleKey) = (item.attempt, item.throttleKey)
        let quality = attempts[attempt.bookId]?.quality ?? .original
        // Re-encoding sizes each page to match this device's native display density.
        let job = DownloadProcessingJob(
            staged: item.file,
            quality: quality,
            displayProfile: quality == .original ? nil : DeviceDisplayProfile.current(),
            validate: validateBook,
        )
        if quality != .original {
            progressById[attempt.bookId]?.set(.downloading(progress: 0.85))
        }
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            guard let self else { return }
            let mapped = 0.85 + min(max(fraction, 0.0), 1.0) * 0.15
            guard progressThrottle.shouldEmit(taskId: throttleKey, progress: mapped) else { return }
            Task { @MainActor [weak self] in
                guard let self, isCurrent(attempt) else { return }
                progressById[attempt.bookId]?.set(.downloading(progress: mapped))
            }
        }

        activeCompressionTasks[attempt.bookId] = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { try job.run(onProgress: report) }
            let outcome = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            defer { job.discardTemporaryFiles() }
            guard let self else { return }
            progressThrottle.clear(taskId: throttleKey)
            // A stale attempt must not touch state that now belongs to a newer one.
            guard isCurrent(attempt) else { return }
            activeCompressionTasks.removeValue(forKey: attempt.bookId)
            switch outcome {
                case let .success(output):
                    await commitDownloadedFile(DownloadCommitContext(
                        bookId: attempt.bookId,
                        sourceURL: output.url,
                        size: output.size,
                        appliedQuality: output.appliedQuality,
                    ))
                case let .failure(error):
                    finishFailure(bookId: attempt.bookId, error: error)
            }
        }
    }

    private func commitDownloadedFile(_ context: DownloadCommitContext) async {
        let bookId = context.bookId
        let dest = booksDirectory.appendingPathComponent("\(bookId).epub")
        let replacedBytes = DownloadValidator.byteCount(of: dest)
        do {
            try context.install(at: dest)
        } catch {
            finishFailure(bookId: bookId, error: error)
            return
        }
        FileManager.default.excludeFromBackup(dest)
        EPUBParser.evictCachedDocument(for: dest)
        localMutationGeneration &+= 1
        if cachedFileNames.insert(dest.lastPathComponent).inserted {
            localFilesRevision &+= 1
            downloadedBytes += context.size
        } else {
            downloadedBytes = max(0, downloadedBytes - replacedBytes + context.size)
        }
        cachedFileStems.insert(bookId)
        expectedFileNameById[bookId] = dest.lastPathComponent
        lastAppliedQualityById[bookId] = context.appliedQuality
        let attempt = attempts[bookId]
        // Counted before the queues continue, which could otherwise report the background events as handled.
        pendingBackgroundFinalizations += 1
        let handler = endAttempt(bookId: bookId, completion: attempt.map {
            PersistedDownloadCompletion($0, fileName: dest.lastPathComponent, appliedQuality: context.appliedQuality)
        })
        progressById[bookId]?.lastErrorMessage = nil
        progressById[bookId]?.set(.downloaded)
        handler?(.success(dest))
        await onBackgroundDownloadCommitted?(DownloadCompletionResult(
            bookId: bookId,
            localURL: dest,
            appliedQuality: context.appliedQuality,
            serverId: attempt?.serverId,
            userId: attempt?.userId,
        ))
        pendingBackgroundFinalizations -= 1
        completeBackgroundEventsIfIdle()
    }

    private func endAttempt(
        bookId: String,
        completion: PersistedDownloadCompletion? = nil,
    ) -> ((Result<URL, Error>) -> Void)? {
        if let attempt = attempts.removeValue(forKey: bookId) {
            ledger.end(bookId: bookId, token: attempt.token, completion: completion)
        }
        forgetSystemCancellations(of: bookId)
        let handler = completionHandlers.removeValue(forKey: bookId)
        continueQueues()
        return handler
    }

    /// Ends an attempt without touching the destination. A readable older copy keeps the book `.downloaded`, with the
    /// reason exposed through `lastErrorMessage`. Cancellation is silent.
    func finishFailure(bookId: String, error: Error) {
        let handler = endAttempt(bookId: bookId)
        let nsError = error as NSError
        if error is CancellationError || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
            restoreLocalState(bookId: bookId)
            return
        }
        let message = error.localizedDescription
        progressById[bookId]?.lastErrorMessage = message
        progressById[bookId]?.set(hasExistingLocalFile(bookId: bookId) ? .downloaded : .failed(message))
        handler?(.failure(error))
        onDownloadFailed?(bookId, error)
    }
}

/// Runs on the session's serial delegate queue; everything is forwarded in order.
extension DownloadManager: URLSessionDownloadDelegate {
    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64,
    ) {
        let fraction = totalBytesExpectedToWrite > 0
            ? min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
            : 0.0
        guard progressThrottle.shouldEmit(taskId: downloadTask.taskIdentifier, progress: fraction) else { return }
        delegateEvents.yield(.progress(DownloadTaskReference(downloadTask), fraction: fraction))
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL,
    ) {
        // The system deletes `location` when this method returns, so stage it synchronously (off main).
        let staged = Result {
            try StagedDownload.stage(
                location,
                response: downloadTask.response,
                requestURL: downloadTask.originalRequest?.url,
                token: BackgroundTaskMetadata(taskDescription: downloadTask.taskDescription)?.token,
            )
        }
        delegateEvents.yield(.finished(DownloadTaskReference(downloadTask), staged))
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?,
    ) {
        guard let error else { return }
        delegateEvents.yield(.failed(DownloadTaskReference(task), error))
    }

    /// Not called for background sessions, which follow every redirect; `StagedDownload` rejects those afterwards. The token
    /// does not get that far either, see `JellyfinClient.downloadURLRequest(for:)`.
    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void,
    ) {
        completionHandler(SameOriginPolicy.redirect(of: task.originalRequest, to: request))
    }

    public nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        delegateEvents.yield(.backgroundEventsFinished)
    }
}
