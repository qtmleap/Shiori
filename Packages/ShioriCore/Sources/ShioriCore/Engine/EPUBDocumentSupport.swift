import Foundation
import UIKit
import ZIPFoundation

// MARK: - Support types

/// Cached decoded bitmap together with the max-pixel request it satisfied.
final class CachedImage {
    let image: UIImage
    let requestedMaxPixel: Int

    init(image: UIImage, requestedMaxPixel: Int) {
        self.image = image
        self.requestedMaxPixel = requestedMaxPixel
    }
}

/// Identifies one logical decode request so concurrent callers can share a single in-flight task.
struct LoadKey: Hashable {
    enum Tier: Hashable {
        case page
        case hiRes
        case thumbnail
    }

    let index: Int
    let maxPixel: Int
    let tier: Tier
}

struct WideState {
    var indices = Set<Int>()
    var isComplete = false
}

struct PrefixReadComplete: Error {}

/// Where the pages of a document come from.
enum PageSource {
    /// `entries` by normalized path, and by its lowercased form.
    case archive(DocumentHandlePool<Archive>, entries: [String: Entry])
    case pdf(PDFDocumentReader)
}

/// Small pool of independent handles of one file (each guarded by exclusivity of checkout) so the page the user is
/// looking at never queues behind thumbnail / prefetch / header-scan work on a single handle.
final class DocumentHandlePool<Handle>: @unchecked Sendable {
    private let condition = NSCondition()
    private let openAdditionalHandle: () -> Handle?
    private var idle: [Handle]
    private var created: Int
    private var maxCount: Int

    /// - Parameter openAdditionalHandle: Returns `nil` when the file `primary` reads cannot be opened again.
    init(primary: Handle, maxCount: Int, openAdditionalHandle: @escaping () -> Handle?) {
        self.openAdditionalHandle = openAdditionalHandle
        idle = [primary]
        created = 1
        self.maxCount = max(1, maxCount)
    }

    /// Foreground work may take any handle; background work always leaves one handle free for the foreground.
    func withHandle<T>(isForeground: Bool, _ body: (Handle) -> T) -> T {
        let handle = acquire(isForeground: isForeground)
        defer { release(handle) }
        return body(handle)
    }

    private func acquire(isForeground: Bool) -> Handle {
        condition.lock()
        defer { condition.unlock() }
        while true {
            let inUse = created - idle.count
            let limit = isForeground ? maxCount : max(1, maxCount - 1)
            if inUse < limit {
                if let handle = idle.popLast() {
                    return handle
                }
                if created < maxCount {
                    if let handle = openAdditionalHandle() {
                        created += 1
                        return handle
                    }
                    // Could not open an additional handle; settle for what exists.
                    maxCount = created
                    continue
                }
            }
            condition.wait()
        }
    }

    private func release(_ handle: Handle) {
        condition.lock()
        idle.append(handle)
        condition.signal()
        condition.unlock()
    }
}

extension DocumentHandlePool where Handle == Archive {
    /// - Parameter fingerprint: The file `primary` was opened from; `nil` = unknown.
    convenience init(url: URL, primary: Archive, fingerprint: EPUBFileFingerprint?) {
        self.init(primary: primary, maxCount: 3) {
            // The entry offsets only fit the file `primary` reads, which stays readable after the file at `url` was replaced.
            guard let fingerprint, fingerprint == EPUBFileFingerprint(url: url),
                  let archive = try? Archive(url: url, accessMode: .read),
                  fingerprint == EPUBFileFingerprint(url: url) else { return nil }
            return archive
        }
    }
}

// MARK: - Page loader

/// Serialises *bookkeeping only*; the heavy ZIP extraction / ImageIO decode runs in detached tasks so the actor is
/// never blocked. Provides in-flight de-duplication, foreground-over-background priority and prefetch generations.
actor PageImageLoader {
    private struct Inflight {
        let task: Task<UIImage?, Never>
        let isPrefetch: Bool
    }

    private weak var document: EPUBDocument?
    private var inflight: [LoadKey: Inflight] = [:]
    private var generation: UInt64 = 0
    private var prefetchDriver: Task<Void, Never>?

    init(document: EPUBDocument) {
        self.document = document
    }

    /// Joins an identical in-flight decode when one exists (awaiting from a higher-priority task escalates it),
    /// otherwise starts a detached decode at the requested priority.
    func load(
        _ key: LoadKey,
        isForeground: Bool,
        isPrefetch: Bool = false,
        expectedGeneration: UInt64? = nil,
    ) async -> UIImage? {
        if let existing = inflight[key] {
            if isForeground && existing.isPrefetch {
                // Adopt the prefetch decode so a later prefetch-plan change cannot cancel it under a visible page.
                inflight[key] = Inflight(task: existing.task, isPrefetch: false)
            }
            return await existing.task.value
        }
        if let expectedGeneration, expectedGeneration != generation {
            return nil
        }
        guard let document else { return nil }

        let task = Task.detached(priority: isForeground ? .userInitiated : .utility) {
            document.decodeBlocking(key: key, isForeground: isForeground)
        }
        inflight[key] = Inflight(task: task, isPrefetch: isPrefetch)
        let result = await task.value
        if let current = inflight[key], current.task == task {
            inflight[key] = nil
        }
        return result
    }

    /// Replaces the current prefetch plan. Prefetch decodes that are no longer wanted are cancelled immediately;
    /// foreground and thumbnail work is never touched.
    func prefetch(keys: [LoadKey], generation newGeneration: UInt64) {
        guard newGeneration >= generation else { return }
        generation = newGeneration

        let wanted = Set(keys)
        for (key, entry) in inflight where entry.isPrefetch && !wanted.contains(key) {
            entry.task.cancel()
            inflight[key] = nil
        }
        prefetchDriver?.cancel()
        prefetchDriver = nil
        guard !keys.isEmpty else { return }

        prefetchDriver = Task.detached(priority: .utility) { [weak self] in
            for key in keys {
                if Task.isCancelled {
                    return
                }
                _ = await self?.load(key, isForeground: false, isPrefetch: true, expectedGeneration: newGeneration)
            }
        }
    }

    func cancelAll() {
        generation &+= 1
        prefetchDriver?.cancel()
        prefetchDriver = nil
        for entry in inflight.values {
            entry.task.cancel()
        }
        inflight.removeAll()
    }
}
