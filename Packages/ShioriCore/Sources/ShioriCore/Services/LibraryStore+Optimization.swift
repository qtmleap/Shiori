import Foundation

/// Writes an optimized copy of `input` to `output` (which is never the book file itself).
typealias DownloadedBookCompressor = @Sendable (
    _ input: URL,
    _ output: URL,
    _ quality: DownloadQuality,
    _ displayProfile: DeviceDisplayProfile,
    _ onProgress: @escaping @Sendable (Double) -> Void,
) async throws -> EPUBCompressor.Result

/// What happened to one book of the batch.
private enum OptimizationStep {
    case cancelled
    /// Unreadable before or after the compression, or deleted / replaced during it: nothing was changed.
    case failed
    /// Could not be made any smaller; the file was left as it is.
    case unchanged
    case optimized(savedBytes: Int64)
}

/// Distinguishes a file from a newer one written to the same path.
private struct FileIdentity: Equatable {
    let number: UInt64
    let size: Int64
    let modified: Date

    init?(url: URL) {
        // `FileManager`, not `URL.resourceValues`, whose per-instance cache could return the old values.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.systemFileNumber] as? UInt64,
              let size = attributes[.size] as? Int64,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        self.number = number
        self.size = size
        self.modified = modified
    }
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
        /// Downloads replaced by a smaller copy.
        public internal(set) var optimizedCount = 0
        /// Downloads that already had the requested quality.
        public internal(set) var skippedCount = 0
        /// Downloads that could not be made any smaller.
        public internal(set) var unchangedCount = 0
        /// Downloads that could not be optimized. Their files are intact.
        public internal(set) var failedCount = 0
        public internal(set) var savedBytes: Int64 = 0
        public internal(set) var wasCancelled = false
    }

    // MARK: - Download Optimization

    /// Only files that can be downloaded again are ever re-compressed: an imported file or sample is the user's original.
    /// A PDF has no image files that could be re-encoded.
    private func isOptimizable(_ book: MangaItem) -> Bool {
        book.source == .jellyfin && !book.isPDF && downloadManager.hasLocalFile(book)
    }

    /// Downloaded Jellyfin books that have not yet been optimized to at least `target`.
    public func optimizableBooks(for target: DownloadQuality) -> [MangaItem] {
        guard target != .original else { return [] }
        return catalog.books.filter { isOptimizable($0) && $0.needsOptimization(for: target) }
    }

    public func optimizableBookCount(for target: DownloadQuality) -> Int {
        optimizableBooks(for: target).count
    }

    /// Number of downloaded Jellyfin books that have never been optimized (`optimizedQuality == nil`).
    public var unoptimizedDownloadedBookCount: Int {
        catalog.books.count(where: { isOptimizable($0) && !$0.isOptimized })
    }

    public func cancelDownloadOptimization() {
        optimizationTask?.cancel()
    }

    /// Optimizes already-downloaded Jellyfin books in-place using `EPUBCompressor`, skipping any book whose
    /// persisted DB flag (`optimizedQuality`) is already at or above `quality`. Imported books are never touched.
    @discardableResult
    // swiftlint:disable:next cyclomatic_complexity
    public func optimizeDownloadedBooks(
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile? = nil,
    ) async -> BatchOptimizationSummary {
        guard quality != .original else { return BatchOptimizationSummary() }
        if let existing = optimizationTask {
            return await existing.value
        }

        let resolvedProfile = displayProfile ?? DeviceDisplayProfile.current()
        let allDownloaded = catalog.peekAll().filter(isOptimizable)
        let targets = allDownloaded.filter { $0.needsOptimization(for: quality) }
        let skipped = allDownloaded.count - targets.count

        guard !targets.isEmpty else {
            let summary = BatchOptimizationSummary(skippedCount: skipped)
            resetOptimizationProgress(items: [], quality: quality)
            finishOptimization(with: summary)
            return summary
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

        resetOptimizationProgress(items: initialItems, quality: quality)
        isOptimizingDownloads = true
        optimizationPhase = .running

        let task = Task<BatchOptimizationSummary, Never> { @MainActor in
            defer {
                self.optimizationTask = nil
                self.downloadManager.refreshLocalFileIndex()
            }

            var summary = BatchOptimizationSummary(skippedCount: skipped)
            for (index, book) in targets.enumerated() {
                if Task.isCancelled {
                    summary.wasCancelled = true
                    break
                }
                let step = await self.optimizeBook(
                    id: book.id,
                    at: index,
                    quality: quality,
                    displayProfile: resolvedProfile,
                )
                switch step {
                    case .cancelled:
                        // Nothing works on this book any more.
                        self.optimizationItems[index].status = .pending
                        summary.wasCancelled = true
                    case .failed:
                        self.optimizationItems[index].status = .failed
                        summary.failedCount += 1
                    case .unchanged:
                        summary.unchangedCount += 1
                    case let .optimized(savedBytes):
                        summary.optimizedCount += 1
                        summary.savedBytes += savedBytes
                }
                if summary.wasCancelled {
                    break
                }
                self.optimizationCompletedCount += 1
            }
            self.finishOptimization(with: summary)
            return summary
        }

        optimizationTask = task
        return await task.value
    }

    private func resetOptimizationProgress(items: [BookOptimizationItem], quality: DownloadQuality) {
        activeOptimizationQuality = quality
        optimizationCompletedCount = 0
        optimizationTotalCount = items.count
        optimizationItems = items
        optimizationTotalOriginalBytes = 0
        optimizationTotalSavedBytes = 0
        lastOptimizationSummary = nil
    }

    private func finishOptimization(with summary: BatchOptimizationSummary) {
        isOptimizingDownloads = false
        lastOptimizationSummary = summary
        optimizationPhase = .resolve(isRunning: false, summary: summary)
    }

    /// Compresses one book off the main actor, then swaps the result in if the file it was made from is still the
    /// book's current download.
    private func optimizeBook(
        id: String,
        at index: Int,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile,
    ) async -> OptimizationStep {
        guard let localURL = localFileURL(forBookId: id), let source = FileIdentity(url: localURL) else {
            return .failed
        }
        let generation = downloadManager.downloadGeneration(for: id)
        optimizationItems[index].status = .processing(progress: 0.0)

        let tempOut = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-opt.epub")
        defer { try? FileManager.default.removeItem(at: tempOut) }
        let (compress, validate) = (compressDownloadedBook, validateOptimizedBook)
        let report = progressReporter(at: index)
        let worker = Task.detached(priority: .utility) {
            let result = try await compress(localURL, tempOut, quality, displayProfile, report)
            // An unreadable copy must never replace a readable download.
            if result.isSmaller {
                _ = try validate(tempOut)
            }
            return result
        }
        let compression = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }

        // Nothing below suspends, so what is checked here still holds when the file is replaced.
        if Task.isCancelled {
            return .cancelled
        }
        guard case let .success(result) = compression,
              downloadManager.downloadGeneration(for: id) == generation,
              localFileURL(forBookId: id) == localURL,
              FileIdentity(url: localURL) == source
        else { return .failed }

        if result.isSmaller {
            do {
                _ = try FileManager.default.replaceItemAt(localURL, withItemAt: tempOut)
            } catch {
                return .failed
            }
            FileManager.default.excludeFromBackup(localURL)
            EPUBParser.evictCachedDocument(for: localURL)
        }
        let savedBytes = recordOptimization(of: id, at: index, quality: quality, result: result)
        return result.isSmaller ? .optimized(savedBytes: savedBytes) : .unchanged
    }

    private func localFileURL(forBookId id: String) -> URL? {
        guard let book = catalog.peek(id: id), isOptimizable(book) else { return nil }
        return downloadManager.localURL(for: book)
    }

    /// Updates the item row, the totals and the persisted book; returns the bytes saved.
    private func recordOptimization(
        of id: String,
        at index: Int,
        quality: DownloadQuality,
        result: EPUBCompressor.Result,
    ) -> Int64 {
        let replaced = result.isSmaller
        let newSize = replaced ? result.compressedBytes : result.originalBytes
        let saved = result.originalBytes - newSize
        optimizationItems[index].status = replaced
            ? .completed(originalBytes: result.originalBytes, optimizedBytes: newSize)
            : .unchanged(bytes: result.originalBytes)
        optimizationTotalOriginalBytes += result.originalBytes
        optimizationTotalSavedBytes += saved
        if let updated = catalog.update(id: id, { item in
            item.fileSizeBytes = newSize
            // An unchanged file still has the quality it had before.
            if replaced {
                item.optimizedQuality = quality
            }
        }) {
            catalog.publish(updated.impact)
            writer?.upsertBook(updated.book)
        }
        return saved
    }

    private func progressReporter(at index: Int) -> @Sendable (Double) -> Void {
        let throttle = ProgressEmitGate()
        return { [weak self] progress in
            guard throttle.shouldEmit(progress: progress) else { return }
            Task { @MainActor [weak self] in
                guard let self, index < optimizationItems.count else { return }
                if case .processing = optimizationItems[index].status {
                    optimizationItems[index].status = .processing(progress: progress)
                }
            }
        }
    }

    /// Default `compressDownloadedBook`.
    nonisolated static let compressWithEPUBCompressor: DownloadedBookCompressor = { input, output, quality, profile, report in
        // The server did not say that it is one.
        if PDFDocumentReader.isPDF(at: input) {
            let size = DownloadValidator.byteCount(of: input)
            return .init(originalBytes: size, compressedBytes: size, processedImageCount: 0, reencodedImageCount: 0)
        }
        return try EPUBCompressor.compress(
            inputURL: input,
            outputURL: output,
            quality: quality,
            displayProfile: profile,
            onProgress: report,
        )
    }
}

extension EPUBCompressor.Result {
    fileprivate var isSmaller: Bool {
        compressedBytes > 0 && compressedBytes < originalBytes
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
