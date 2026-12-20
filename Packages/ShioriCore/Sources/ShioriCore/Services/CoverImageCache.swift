import Foundation
import Nuke
import UIKit

/// Cover artwork loader & disk/memory cache powered by MIT-licensed `Nuke` (`ImagePipeline` + `DataCache`).
///
/// - Local EPUBs: `EPUBParser.extractCoverImageFast(from:maxPixelDimension:)` (down-sampled ≤ 600 px, never touches
///   `EPUBParser`'s document cache), then stored once in Nuke's memory + disk cache under a stable key.
/// - Jellyfin: a single `ImageRequest` (`resize 480×680` processor + stable `imageID`) loaded by the pipeline, which
///   owns memory + disk caching and decompression. No second manual disk write, no extra `preparingForDisplay()`.
/// - Concurrent loads of the same key are de-duplicated via an in-flight table. Loads are structured `async`, so a
///   cancelled SwiftUI `.task` cancels its awaiting caller.
@MainActor
public final class CoverImageCache {
    public static let shared = CoverImageCache()

    /// Target size (points) for remote cover thumbnails.
    public nonisolated static let remoteCoverSize = CGSize(width: 480, height: 680)
    /// Longest edge (pixels) for local EPUB cover extraction.
    public nonisolated static let localCoverMaxPixel: CGFloat = 600

    private let pipeline: ImagePipeline
    private var inFlight: [String: InFlightLoad] = [:]

    /// One shared load per cache key; cancelled only when every awaiting caller is cancelled.
    private final class InFlightLoad {
        let token: UUID
        let task: Task<UIImage?, Never>
        var waiters = 0

        init(token: UUID, task: Task<UIImage?, Never>) {
            self.token = token
            self.task = task
        }
    }

    private init() {
        let diskCache = try? DataCache(name: "jp.qleap.shiori.covers")
        diskCache?.sizeLimit = 150 * 1024 * 1024
        pipeline = ImagePipeline { config in
            config.dataCache = diskCache
            config.imageCache = ImageCache.shared
            // Store only the processed (resized) thumbnails on disk, not the full originals.
            config.dataCachePolicy = .storeEncodedImages
            config.dataLoadingQueue.maxConcurrentOperationCount = 4
        }
    }

    // MARK: - Keys & Requests

    /// Stable cache key for a book's cover. Includes `primaryImageTag` so a changed server artwork busts the cache.
    public nonisolated static func cacheKey(bookId: String, imageTag: String?) -> String {
        if let imageTag, !imageTag.isEmpty {
            return "\(bookId)#\(imageTag)"
        }
        return bookId
    }

    public nonisolated static func cacheKey(for item: MangaItem) -> String {
        cacheKey(bookId: item.id, imageTag: item.primaryImageTag)
    }

    private static func placeholderURL(forKey key: String) -> URL {
        var safe = String()
        safe.reserveCapacity(key.count)
        for scalar in key.unicodeScalars {
            let value = scalar.value
            let isSafe = (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122) ||
                value ==
                45 || value == 95
            safe.unicodeScalars.append(isSafe ? scalar : UnicodeScalar(95)!)
        }
        return URL(string: "shiori-cover://\(safe)")!
    }

    /// The single request builder used for every lookup / store / load, so memory-cache keys always match
    /// (Nuke's memory key includes `imageID` **and** processors).
    private func request(forKey key: String, remoteURL: URL? = nil) -> ImageRequest {
        var request = ImageRequest(
            url: remoteURL ?? Self.placeholderURL(forKey: key),
            processors: [.resize(size: Self.remoteCoverSize)],
        )
        request.imageID = "shiori-cover/\(key)"
        return request
    }

    // MARK: - Synchronous Lookup

    /// Memory-only O(1) lookup safe to call synchronously inside SwiftUI `body` (zero disk I/O).
    public func cachedImage(forKey key: String) -> UIImage? {
        pipeline.cache.cachedImage(for: request(forKey: key), caches: [.memory])?.image
    }

    /// Memory-only lookup for a book (uses `cacheKey(for:)`).
    public func cachedImage(for item: MangaItem) -> UIImage? {
        cachedImage(forKey: Self.cacheKey(for: item))
    }

    /// Memory-only lookup with plain values (for views that do not hold a `MangaItem`).
    public func cachedImage(bookId: String, imageTag: String?) -> UIImage? {
        cachedImage(forKey: Self.cacheKey(bookId: bookId, imageTag: imageTag))
    }

    // MARK: - Store

    /// Stores an already-decoded cover: memory immediately, encoded disk copy off the main thread.
    public func store(_ image: UIImage, forKey key: String) {
        let request = request(forKey: key)
        let container = ImageContainer(image: image)
        pipeline.cache.storeCachedImage(container, for: request, caches: [.memory])
        let pipeline = pipeline
        Task.detached(priority: .utility) {
            pipeline.cache.storeCachedImage(container, for: request, caches: [.disk])
        }
    }

    public func store(_ image: UIImage, for item: MangaItem) {
        store(image, forKey: Self.cacheKey(for: item))
    }

    // MARK: - Async Load

    /// Loads a cover using only plain values — views can call this without any environment objects:
    ///
    /// ```swift
    /// .task(id: CoverImageCache.cacheKey(for: book)) {
    ///     image = await CoverImageCache.shared.loadCover(
    ///         bookId: book.id, imageTag: book.primaryImageTag,
    ///         localFileURL: downloadManager.localURL(for: book),
    ///         remoteURL: jellyfinClient.coverImageURL(itemId: jfId, tag: book.primaryImageTag))
    /// }
    /// ```
    ///
    /// Order: memory → disk (Nuke) → local EPUB fast extraction → remote Jellyfin.
    /// Returns `nil` when the calling task is cancelled before completion.
    public func loadCover(bookId: String, imageTag: String?, localFileURL: URL?, remoteURL: URL?) async -> UIImage? {
        let key = Self.cacheKey(bookId: bookId, imageTag: imageTag)
        if let hit = cachedImage(forKey: key) { return hit }

        let entry: InFlightLoad
        if let existing = inFlight[key] {
            entry = existing
        } else {
            let token = UUID()
            let remoteRequest = remoteURL.map { request(forKey: key, remoteURL: $0) }
            let placeholderRequest = request(forKey: key)
            let pipeline = pipeline
            let task = Task { [weak self] in
                let image = await Self.resolveCover(
                    pipeline: pipeline,
                    placeholderRequest: placeholderRequest,
                    remoteRequest: remoteRequest,
                    localFileURL: localFileURL,
                )
                self?.finishLoad(forKey: key, token: token)
                return image
            }
            entry = InFlightLoad(token: token, task: task)
            inFlight[key] = entry
        }

        entry.waiters += 1
        let token = entry.token
        let sharedTask = entry.task
        let result = await withTaskCancellationHandler {
            await sharedTask.value
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.releaseWaiter(forKey: key, token: token)
            }
        }
        if Task.isCancelled { return nil }
        entry.waiters = max(0, entry.waiters - 1)
        return result
    }

    /// Back-compat convenience. Prefer `loadCover(bookId:imageTag:localFileURL:remoteURL:)`.
    public func loadCover(for item: MangaItem, jellyfinClient: JellyfinClient, localFileURL: URL?) async -> UIImage? {
        let remoteURL = item.jellyfinItemId.flatMap { jellyfinClient.coverImageURL(itemId: $0, tag: item.primaryImageTag) }
        return await loadCover(
            bookId: item.id,
            imageTag: item.primaryImageTag,
            localFileURL: localFileURL,
            remoteURL: remoteURL,
        )
    }

    /// Cancels the shared load once every awaiting caller has been cancelled.
    private func releaseWaiter(forKey key: String, token: UUID) {
        guard let entry = inFlight[key], entry.token == token else { return }
        entry.waiters = max(0, entry.waiters - 1)
        if entry.waiters == 0 {
            entry.task.cancel()
            inFlight[key] = nil
        }
    }

    private func finishLoad(forKey key: String, token: UUID) {
        if inFlight[key]?.token == token {
            inFlight[key] = nil
        }
    }

    /// Runs entirely off the main actor (nonisolated async): disk lookups, EPUB extraction and image encoding
    /// for the disk cache never block the UI. Cancellation of the shared task propagates into each step.
    private nonisolated static func resolveCover(
        pipeline: ImagePipeline,
        placeholderRequest: ImageRequest,
        remoteRequest: ImageRequest?,
        localFileURL: URL?,
    ) async -> UIImage? {
        // 1. Nuke disk cache.
        if let disk = pipeline.cache.cachedImage(for: placeholderRequest, caches: [.disk])?.image {
            pipeline.cache.storeCachedImage(ImageContainer(image: disk), for: placeholderRequest, caches: [.memory])
            return disk
        }
        if Task.isCancelled { return nil }

        // 2. Local EPUB: down-sampled fast extraction (no document cache pollution, no full-resolution decode).
        if let localFileURL, FileManager.default.fileExists(atPath: localFileURL.path),
           let extracted = EPUBParser.extractCoverImageFast(from: localFileURL, maxPixelDimension: localCoverMaxPixel)
        {
            let container = ImageContainer(image: extracted)
            pipeline.cache.storeCachedImage(container, for: placeholderRequest, caches: [.memory])
            if Task.isCancelled { return extracted }
            // Encoding for the disk cache happens here, off the main thread.
            pipeline.cache.storeCachedImage(container, for: placeholderRequest, caches: [.disk])
            return extracted
        }
        if Task.isCancelled { return nil }

        // 3. Remote Jellyfin artwork via the pipeline (memory + processed-image disk cache handled by Nuke).
        if let remoteRequest {
            return try? await pipeline.image(for: remoteRequest)
        }
        return nil
    }

    // MARK: - Maintenance

    public func removeCover(bookId: String, imageTag: String?) {
        pipeline.cache.removeCachedImage(for: request(forKey: Self.cacheKey(bookId: bookId, imageTag: imageTag)))
    }

    public func clearAll() {
        for entry in inFlight.values { entry.task.cancel() }
        inFlight.removeAll()
        pipeline.cache.removeAll()
    }
}
