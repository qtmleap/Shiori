import Foundation

/// Result of optimizing a single downloaded book.
private struct OptimizationOutcome: Sendable {
    let originalBytes: Int64
    let newSize: Int64
    let saved: Int64
    let replaced: Bool
}

extension LibraryStore {
    /// Overall fractional progress (`0.0...1.0`) across all books including the active book's page progress.
    public var optimizationOverallFraction: Double {
        guard optimizationTotalCount > 0 else { return 0.0 }
        var sum = 0.0
        for item in optimizationItems {
            switch item.status {
                case .pending:
                    break
                case let .processing(progress):
                    sum += min(max(progress, 0.0), 1.0)
                case .completed, .unchanged, .failed:
                    sum += 1.0
            }
        }
        return min(max(sum / Double(optimizationTotalCount), 0.0), 1.0)
    }

    public struct BookOptimizationItem: Identifiable, Sendable, Equatable {
        public enum Status: Sendable, Equatable {
            case pending
            case processing(progress: Double)
            case completed(originalBytes: Int64, optimizedBytes: Int64)
            case unchanged(bytes: Int64)
            case failed
        }

        public let id: String
        public let title: String
        public let originalBytes: Int64
        public var status: Status

        public init(id: String, title: String, originalBytes: Int64, status: Status = .pending) {
            self.id = id
            self.title = title
            self.originalBytes = originalBytes
            self.status = status
        }

        /// Percentage saved (`0...100`), or `nil` if not completed with savings.
        public var savedPercent: Double? {
            guard case let .completed(orig, opt) = status, orig > 0, opt < orig else { return nil }
            return Double(orig - opt) / Double(orig) * 100.0
        }
    }

    public struct BatchOptimizationSummary: Sendable, Equatable {
        public let optimizedCount: Int
        public let skippedCount: Int
        public let savedBytes: Int64
        public let wasCancelled: Bool
    }

    // MARK: - Download Optimization

    /// Number of locally downloaded books that have not yet been optimized to at least `target`.
    public func optimizableBookCount(for target: DownloadQuality) -> Int {
        guard target != .original else { return 0 }
        return catalog.books.reduce(into: 0) { count, book in
            if downloadManager.hasLocalFile(book), book.needsOptimization(for: target) {
                count += 1
            }
        }
    }

    /// Number of locally downloaded books that have never been optimized (`optimizedQuality == nil`).
    public var unoptimizedDownloadedBookCount: Int {
        catalog.books.reduce(into: 0) { count, book in
            if downloadManager.hasLocalFile(book), !book.isOptimized {
                count += 1
            }
        }
    }

    public func cancelDownloadOptimization() {
        optimizationTask?.cancel()
    }

    /// Optimizes already-downloaded EPUB files in-place using `EPUBCompressor`, skipping any book whose
    /// persisted DB flag (`optimizedQuality`) is already at or above `quality`.
    @discardableResult
    // swiftlint:disable:next cyclomatic_complexity
    public func optimizeDownloadedBooks(
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile? = nil,
    ) async -> BatchOptimizationSummary {
        guard quality != .original else {
            return BatchOptimizationSummary(optimizedCount: 0, skippedCount: 0, savedBytes: 0, wasCancelled: false)
        }
        if let existing = optimizationTask {
            return await existing.value
        }

        let resolvedProfile = displayProfile ?? DeviceDisplayProfile.current()
        let allDownloaded = catalog.peekAll().filter { downloadManager.hasLocalFile($0) }
        let targets = allDownloaded.filter { $0.needsOptimization(for: quality) }
        let skipped = allDownloaded.count - targets.count

        guard !targets.isEmpty else {
            return BatchOptimizationSummary(optimizedCount: 0, skippedCount: skipped, savedBytes: 0, wasCancelled: false)
        }

        var initialItems: [BookOptimizationItem] = []
        initialItems.reserveCapacity(targets.count)
        for book in targets {
            let bytes: Int64 = if let known = book.fileSizeBytes, known > 0 {
                known
            } else if let url = downloadManager.localURL(for: book),
                      let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            {
                Int64(sz)
            } else {
                0
            }
            initialItems.append(BookOptimizationItem(id: book.id, title: book.displayTitle, originalBytes: bytes))
        }

        isOptimizingDownloads = true
        activeOptimizationQuality = quality
        optimizationCompletedCount = 0
        optimizationTotalCount = targets.count
        optimizationItems = initialItems
        optimizationTotalOriginalBytes = 0
        optimizationTotalSavedBytes = 0

        let task = Task<BatchOptimizationSummary, Never> { @MainActor in
            defer {
                self.isOptimizingDownloads = false
                self.optimizationTask = nil
                self.downloadManager.refreshLocalFileIndex()
            }

            var optimizedCount = 0
            var totalSavedBytes: Int64 = 0
            var cancelled = false

            for (index, book) in targets.enumerated() {
                if Task.isCancelled {
                    cancelled = true
                    break
                }
                guard let localURL = self.downloadManager.localURL(for: book) else {
                    self.optimizationItems[index].status = .failed
                    self.optimizationCompletedCount += 1
                    continue
                }

                self.optimizationItems[index].status = .processing(progress: 0.0)
                let throttle = ProgressEmitGate()

                let outcome = await Self.optimizeFile(
                    at: localURL,
                    quality: quality,
                    displayProfile: resolvedProfile,
                ) { [weak self] progress in
                    guard throttle.shouldEmit(progress: progress) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, index < optimizationItems.count else { return }
                        if case .processing = optimizationItems[index].status {
                            optimizationItems[index].status = .processing(progress: progress)
                        }
                    }
                }

                if Task.isCancelled {
                    cancelled = true
                    break
                }

                if let outcome {
                    if outcome.replaced {
                        EPUBParser.evictCachedDocument(for: localURL)
                        self.optimizationItems[index].status = .completed(
                            originalBytes: outcome.originalBytes,
                            optimizedBytes: outcome.newSize,
                        )
                    } else {
                        self.optimizationItems[index].status = .unchanged(bytes: outcome.originalBytes)
                    }
                    self.optimizationTotalOriginalBytes += outcome.originalBytes
                    self.optimizationTotalSavedBytes += outcome.saved
                    totalSavedBytes += outcome.saved
                    optimizedCount += 1
                    if let updated = self.catalog.update(id: book.id, { item in
                        item.fileSizeBytes = outcome.newSize
                        item.optimizedQuality = quality
                    }) {
                        self.catalog.publish(updated.impact)
                        self.writer?.upsertBook(updated.book)
                    }
                } else {
                    self.optimizationItems[index].status = .failed
                }
                self.optimizationCompletedCount += 1
            }

            return BatchOptimizationSummary(
                optimizedCount: optimizedCount,
                skippedCount: skipped,
                savedBytes: totalSavedBytes,
                wasCancelled: cancelled,
            )
        }

        optimizationTask = task
        return await task.value
    }

    /// Compresses one downloaded EPUB off the main actor and swaps it in place when the result is smaller.
    private nonisolated static func optimizeFile(
        at localURL: URL,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile,
        onProgress: @escaping @Sendable (Double) -> Void,
    ) async -> OptimizationOutcome? {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let tempOut = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-opt.epub")
            defer { try? fm.removeItem(at: tempOut) }
            do {
                let res = try EPUBCompressor.compress(
                    inputURL: localURL,
                    outputURL: tempOut,
                    quality: quality,
                    displayProfile: displayProfile,
                    onProgress: onProgress,
                )
                guard res.compressedBytes > 0, res.compressedBytes < res.originalBytes else {
                    return OptimizationOutcome(
                        originalBytes: res.originalBytes,
                        newSize: res.originalBytes,
                        saved: 0,
                        replaced: false,
                    )
                }
                _ = try fm.replaceItemAt(localURL, withItemAt: tempOut)
                return OptimizationOutcome(
                    originalBytes: res.originalBytes,
                    newSize: res.compressedBytes,
                    saved: res.originalBytes - res.compressedBytes,
                    replaced: true,
                )
            } catch {
                return nil
            }
        }.value
    }
}

/// Lock-protected throttle for per-book page compression progress callbacks.
private final class ProgressEmitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTime: CFAbsoluteTime = 0
    private var lastProgress: Double = -1

    func shouldEmit(progress: Double) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        defer { lock.unlock() }
        if progress >= 1.0 || lastProgress < 0 {
            lastTime = now
            lastProgress = progress
            return true
        }
        guard (now - lastTime) >= 0.08 && abs(progress - lastProgress) >= 0.02 else {
            return false
        }
        lastTime = now
        lastProgress = progress
        return true
    }
}
