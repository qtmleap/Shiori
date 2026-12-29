import Foundation
import os
import UIKit

extension EPUBDocument {
    // MARK: Aspect ratio & spreads

    func noteSourceSize(_ size: CGSize, at index: Int) {
        guard size.width > 0, size.height > 0 else { return }
        aspectState.withLock { $0[index] = size.width / size.height }
        sourceMaxPixelState.withLock { $0[index] = Int(max(size.width, size.height).rounded(.up)) }
        if size.width > size.height * Self.wideAspectThreshold {
            wideState.withLock { $0.indices.insert(index) }
        }
    }

    /// Width / height of the page's source image when already known (decoded earlier, header-scanned, or restored
    /// from the persistent cache). Use it to reserve Webtoon cell heights before decoding.
    public func pageAspectRatio(at index: Int) -> CGFloat? {
        guard pages.indices.contains(index) else { return nil }
        if let known = aspectState.withLock({ $0[index] }) {
            return known
        }
        if let cached = cachedBestPageImage(at: index), cached.size.height > 0 {
            return cached.size.width / cached.size.height
        }
        return nil
    }

    private func hasWideHint(_ page: EPUBPage) -> Bool {
        guard let hint = page.spreadHint else { return false }
        return hint.contains("center") || hint.contains("viewport-wide")
    }

    /// Wide pages known so far (spread hints + anything measured). Cheap, never touches the archive.
    public func knownWidePageIndices() -> Set<Int> {
        var result = wideState.withLock { $0.indices }
        for page in pages where hasWideHint(page) {
            result.insert(page.id)
        }
        return result
    }

    /// Indices of reflowable text chapters. They can never share a double-page spread, so the reader keeps each one in
    /// its own single slot.
    public func textPageIndices() -> Set<Int> {
        var result = Set<Int>()
        for page in pages {
            if case .text = page.content {
                result.insert(page.id)
            }
        }
        return result
    }

    /// Synchronous header-only scan (kept for source compatibility).
    public func detectWidePageIndices() -> Set<Int> {
        scanWideBlocking(onBatchFound: nil)
    }

    /// Determines spread (見開き) pages by reading only the first ~64 KB of each image entry and asking ImageIO for
    /// pixel dimensions — no bitmap decode. Results (and per-page aspect ratios) are persisted so later opens are
    /// instant. `onBatchFound` receives *newly discovered* wide indices in batches; the return value is the full set.
    /// Cancelling the calling task stops the scan promptly.
    public func detectWidePageIndicesHeaderOnly(
        onBatchFound: (@Sendable (Set<Int>) -> Void)? = nil,
    ) async -> Set<Int> {
        let state = wideState.withLock { $0 }
        if state.isComplete {
            let all = knownWidePageIndices()
            if !all.isEmpty {
                onBatchFound?(all)
            }
            return all
        }
        let task = Task.detached(priority: .utility) { [self] in
            scanWideBlocking(onBatchFound: onBatchFound)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func scanWideBlocking(onBatchFound: (@Sendable (Set<Int>) -> Void)?) -> Set<Int> {
        if wideState.withLock({ $0.isComplete }) {
            return knownWidePageIndices()
        }

        var found = wideState.withLock { $0.indices }
        var pendingBatch = Set<Int>()

        for page in pages where hasWideHint(page) {
            found.insert(page.id)
        }
        if !found.isEmpty {
            onBatchFound?(found)
        }

        var processed = 0
        for page in pages {
            if Task.isCancelled {
                if !pendingBatch.isEmpty {
                    onBatchFound?(pendingBatch)
                }
                return found
            }
            guard case let .image(archivePath) = page.content else { continue }
            if aspectState.withLock({ $0[page.id] }) == nil, let size = readHeaderSize(archivePath: archivePath) {
                noteSourceSize(size, at: page.id)
            }
            if let ratio = aspectState.withLock({ $0[page.id] }), ratio > Self.wideAspectThreshold,
               found.insert(page.id).inserted
            {
                pendingBatch.insert(page.id)
            }
            processed += 1
            if processed % 24 == 0, !pendingBatch.isEmpty {
                onBatchFound?(pendingBatch)
                pendingBatch.removeAll()
            }
        }
        if !pendingBatch.isEmpty {
            onBatchFound?(pendingBatch)
        }
        if Task.isCancelled {
            return found
        }

        let finalFound = found
        wideState.withLock {
            $0.indices.formUnion(finalFound)
            $0.isComplete = true
        }
        persistMeta()
        return found
    }

    private func readHeaderSize(archivePath: String) -> CGSize? {
        for limit in Self.headerReadSteps {
            guard let result = extractPrefix(at: archivePath, limit: limit, isForeground: false) else { return nil }
            if let size = Self.imageSize(from: result.data) {
                return size
            }
            if result.isComplete {
                return nil
            }
        }
        return nil
    }
}
