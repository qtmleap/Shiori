import Foundation

extension DownloadManager {
    // MARK: - Delegate Hops (main actor)

    private func handleProgress(taskId: Int, fraction: Double) {
        guard let bookId = taskToBookId[taskId] else { return }
        let quality = downloadQualityById[bookId] ?? .original
        let displayFraction = quality == .original ? fraction : fraction * 0.85
        progressById[bookId]?.set(.downloading(progress: displayFraction))
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func handleFinished(taskId: Int, staged: Result<(url: URL, size: Int64), Error>) {
        progressThrottle.clear(taskId: taskId)
        guard let bookId = taskToBookId.removeValue(forKey: taskId) else {
            if case let .success(file) = staged { try? FileManager.default.removeItem(at: file.url) }
            return
        }
        activeTasks.removeValue(forKey: bookId)
        let quality = downloadQualityById.removeValue(forKey: bookId) ?? .original
        let handler = completionHandlers.removeValue(forKey: bookId)
        let progress = progressById[bookId]

        switch staged {
            case let .success(file):
                if quality == .original {
                    refreshActiveDownloadCount()
                    commitDownloadedFile(
                        bookId: bookId,
                        sourceURL: file.url,
                        size: file.size,
                        progress: progress,
                        handler: handler,
                    )
                    return
                }

                // Re-encode EPUB images off the main thread using Apple's ImageIO media engine,
                // sizing each page to match this device's native display density.
                let displayProfile = DeviceDisplayProfile.current()
                progress?.set(.downloading(progress: 0.85))
                let throttleKey = -abs(taskId + 1)
                let compressTask = Task { [weak self] in
                    let compressedURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("\(UUID().uuidString)-opt.epub")
                    let outcome: Result<(url: URL, size: Int64), Error> = await Task.detached(priority: .utility) {
                        do {
                            let result = try EPUBCompressor.compress(
                                inputURL: file.url,
                                outputURL: compressedURL,
                                quality: quality,
                                displayProfile: displayProfile,
                                onProgress: { [weak self] progress in
                                    guard let self else { return }
                                    let mapped = 0.85 + min(max(progress, 0.0), 1.0) * 0.15
                                    guard progressThrottle.shouldEmit(taskId: throttleKey, progress: mapped) else { return }
                                    Task { @MainActor [weak self] in
                                        self?.progressById[bookId]?.set(.downloading(progress: mapped))
                                    }
                                },
                            )
                            // Only keep the compressed file if it is actually smaller than the original.
                            if result.compressedBytes > 0 && result.compressedBytes < file.size {
                                try? FileManager.default.removeItem(at: file.url)
                                return .success((compressedURL, result.compressedBytes))
                            } else {
                                try? FileManager.default.removeItem(at: compressedURL)
                                return .success((file.url, file.size))
                            }
                        } catch is CancellationError {
                            try? FileManager.default.removeItem(at: compressedURL)
                            try? FileManager.default.removeItem(at: file.url)
                            return .failure(CancellationError())
                        } catch {
                            // Fall back cleanly to the original downloaded EPUB so downloads never fail on odd archives.
                            try? FileManager.default.removeItem(at: compressedURL)
                            return .success((file.url, file.size))
                        }
                    }.value

                    guard let self else {
                        if case let .success(out) = outcome { try? FileManager.default.removeItem(at: out.url) }
                        return
                    }
                    progressThrottle.clear(taskId: throttleKey)
                    activeCompressionTasks.removeValue(forKey: bookId)
                    refreshActiveDownloadCount()

                    switch outcome {
                        case let .success(finalFile):
                            commitDownloadedFile(
                                bookId: bookId,
                                sourceURL: finalFile.url,
                                size: finalFile.size,
                                progress: progress,
                                handler: handler,
                            )
                        case let .failure(error):
                            if error is CancellationError {
                                progress?.set(.notDownloaded)
                            } else {
                                progress?.set(.failed(error.localizedDescription))
                                handler?(.failure(error))
                            }
                    }
                }
                activeCompressionTasks[bookId] = compressTask
                refreshActiveDownloadCount()
            case let .failure(error):
                refreshActiveDownloadCount()
                progress?.set(.failed(error.localizedDescription))
                handler?(.failure(error))
        }
    }

    private func commitDownloadedFile(
        bookId: String,
        sourceURL: URL,
        size: Int64,
        progress: BookDownloadProgress?,
        handler: ((Result<URL, Error>) -> Void)?,
    ) {
        let dest = booksDirectory.appendingPathComponent("\(bookId).epub")
        do {
            var replacedBytes: Int64 = 0
            if FileManager.default.fileExists(atPath: dest.path) {
                replacedBytes = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: sourceURL, to: dest)
            let inserted = cachedFileNames.insert(dest.lastPathComponent).inserted
            if inserted {
                downloadedBytes += size
            } else {
                downloadedBytes = max(0, downloadedBytes - replacedBytes + size)
            }
            cachedFileStems.insert(bookId)
            expectedFileNameById[bookId] = dest.lastPathComponent
            localFilesRevision &+= 1
            progress?.set(.downloaded)
            handler?(.success(dest))
        } catch {
            try? FileManager.default.removeItem(at: sourceURL)
            progress?.set(.failed(error.localizedDescription))
            handler?(.failure(error))
        }
    }

    private func handleFailure(taskId: Int, error: Error) {
        progressThrottle.clear(taskId: taskId)
        guard let bookId = taskToBookId.removeValue(forKey: taskId) else { return }
        activeTasks.removeValue(forKey: bookId)
        downloadQualityById.removeValue(forKey: bookId)
        refreshActiveDownloadCount()
        let handler = completionHandlers.removeValue(forKey: bookId)
        if (error as NSError).code == NSURLErrorCancelled {
            progressById[bookId]?.set(.notDownloaded)
        } else {
            progressById[bookId]?.set(.failed(error.localizedDescription))
            handler?(.failure(error))
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64,
    ) {
        let taskId = downloadTask.taskIdentifier
        let fraction = totalBytesExpectedToWrite > 0
            ? min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
            : 0.0
        guard progressThrottle.shouldEmit(taskId: taskId, progress: fraction) else { return }
        Task { @MainActor in
            self.handleProgress(taskId: taskId, fraction: fraction)
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL,
    ) {
        let taskId = downloadTask.taskIdentifier
        // The system deletes `location` when this method returns, so stage it synchronously (off main).
        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        let staged: Result<(url: URL, size: Int64), Error>
        do {
            try FileManager.default.moveItem(at: location, to: tempCopy)
            let size = Int64((try? tempCopy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            staged = .success((tempCopy, size))
        } catch {
            staged = .failure(error)
        }
        Task { @MainActor in
            self.handleFinished(taskId: taskId, staged: staged)
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?,
    ) {
        guard let error else { return }
        let taskId = task.taskIdentifier
        Task { @MainActor in
            self.handleFailure(taskId: taskId, error: error)
        }
    }
}
