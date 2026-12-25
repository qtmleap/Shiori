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
/// - Remote covers are requested with credentials in headers. Nuke identifies running requests by URL alone, so its own
///   coalescing is off (two accounts could otherwise share a response), redirects never leave the origin, and
///   `resetForSessionChange()` replaces the pipeline with its connections when the account changes.
/// - Loads only publish into the caches on the main actor, and only if their key was not removed, cleared or stored
///   since they started (see `isCurrent(_:forKey:)`).
@MainActor
public final class CoverImageCache {
    public static let shared = CoverImageCache()

    /// Target size (points) for remote cover thumbnails.
    public nonisolated static let remoteCoverSize = CGSize(width: 480, height: 680)
    /// Longest edge (pixels) for local EPUB cover extraction.
    public nonisolated static let localCoverMaxPixel: CGFloat = 600

    private(set) var pipeline: ImagePipeline
    let diskCache: DataCache?
    /// Known even when the cache could not be opened, whose files would then still be there.
    let diskCacheDirectory: URL
    private let sessionConfiguration: URLSessionConfiguration
    /// Fast path of `cachedImage(forKey:)`: decoded covers by cache key, without building a URL and `ImageRequest`.
    private let decodedCovers: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    private var inFlight: [String: InFlightLoad] = [:]

    /// Bumped by every invalidation. Work that started at an older generation than the last invalidation of its key is
    /// stale.
    private(set) var generation: UInt64 = 0
    private var invalidatedKeys: [String: UInt64] = [:]
    private var clearedGeneration: UInt64 = 0

    /// Test seam: suspends a resolved load before its result is checked and published.
    var didResolveCover: @MainActor (_ key: String) async -> Void = { _ in }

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

    /// - Parameters:
    ///   - name: Directory name of the disk cache.
    ///   - sessionConfiguration: Network configuration; tests pass one with a mock `URLProtocol`.
    init(name: String = "jp.qleap.shiori.covers", sessionConfiguration: URLSessionConfiguration = .default) {
        diskCacheDirectory = URL.cachesDirectory.appendingPathComponent(name, isDirectory: true)
        diskCache = try? DataCache(path: diskCacheDirectory)
        diskCache?.sizeLimit = 150 * 1024 * 1024
        sessionConfiguration.urlCache = nil
        self.sessionConfiguration = sessionConfiguration
        pipeline = Self.makePipeline(diskCache: diskCache, sessionConfiguration: sessionConfiguration)
        // Lives as long as the process; the observer is never removed.
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearMemoryCache() }
        }
    }

    private static func makePipeline(
        diskCache: DataCache?,
        sessionConfiguration: URLSessionConfiguration,
    ) -> ImagePipeline {
        let loader = DataLoader(configuration: sessionConfiguration)
        loader.delegate = SameOriginAuthRedirectDelegate()
        return ImagePipeline { config in
            config.dataLoader = loader
            // `inFlight` already shares loads, per book instead of per URL.
            config.isTaskCoalescingEnabled = false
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
    /// Remote loads do not write to the caches themselves, because Nuke could not tell that the key was invalidated.
    private func request(forKey key: String, remoteRequest: URLRequest? = nil) -> ImageRequest {
        var request = ImageRequest(
            urlRequest: remoteRequest ?? URLRequest(url: Self.placeholderURL(forKey: key)),
            processors: [.resize(size: Self.remoteCoverSize)],
            options: remoteRequest == nil ? [] : [.disableMemoryCacheWrites, .disableDiskCacheWrites],
        )
        request.imageID = "shiori-cover/\(key)"
        return request
    }

    // MARK: - Synchronous Lookup

    /// Memory-only O(1) lookup safe to call synchronously inside SwiftUI `body` (zero disk I/O).
    public func cachedImage(forKey key: String) -> UIImage? {
        if let hit = decodedCovers.object(forKey: key as NSString) { return hit }
        guard let image = pipeline.cache.cachedImage(for: request(forKey: key), caches: [.memory])?.image else { return nil }
        remember(image, forKey: key)
        return image
    }

    private func remember(_ image: UIImage, forKey key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        decodedCovers.setObject(image, forKey: key as NSString, cost: cost)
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
    /// Supersedes a running load of the same key.
    public func store(_ image: UIImage, forKey key: String) {
        invalidate(key)
        storeInMemory(image, forKey: key)
        storeOnDisk(image, forKey: key, generation: generation)
    }

    private func storeInMemory(_ image: UIImage, forKey key: String) {
        remember(image, forKey: key)
        pipeline.cache.storeCachedImage(ImageContainer(image: image), for: request(forKey: key), caches: [.memory])
    }

    /// Encodes off the main thread; the result is dropped if `key` was invalidated meanwhile.
    @discardableResult
    func storeOnDisk(_ image: UIImage, forKey key: String, generation: UInt64) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [weak self] in
            guard let data = ImageEncoders.Default().encode(image) else { return }
            await self?.commitToDisk(data, forKey: key, generation: generation)
        }
    }

    /// Only stages the data; `DataCache` writes it in the background.
    private func commitToDisk(_ data: Data, forKey key: String, generation: UInt64) {
        guard isCurrent(generation, forKey: key) else { return }
        pipeline.cache.storeCachedData(data, for: request(forKey: key))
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
    ///         remoteRequest: jellyfinClient.coverImageURLRequest(itemId: jfId, tag: book.primaryImageTag))
    /// }
    /// ```
    ///
    /// Order: memory → disk (Nuke) → local EPUB fast extraction → remote Jellyfin.
    /// Returns `nil` when the calling task is cancelled before completion. A load that was overtaken by an account change
    /// or a removal is not delivered; after `store(_:forKey:)` callers get the newer cover.
    public func loadCover(
        bookId: String,
        imageTag: String?,
        localFileURL: URL?,
        remoteRequest: URLRequest?,
    ) async -> UIImage? {
        let key = Self.cacheKey(bookId: bookId, imageTag: imageTag)
        if let hit = cachedImage(forKey: key) { return hit }

        let startGeneration = generation
        let entry: InFlightLoad
        if let existing = inFlight[key] {
            entry = existing
        } else {
            let token = UUID()
            let remoteRequest = remoteRequest.map { request(forKey: key, remoteRequest: $0) }
            let placeholderRequest = request(forKey: key)
            let pipeline = pipeline
            let generation = generation
            let didResolveCover = didResolveCover
            let task = Task { [weak self] in
                let resolved = await Self.resolveCover(
                    pipeline: pipeline,
                    placeholderRequest: placeholderRequest,
                    remoteRequest: remoteRequest,
                    localFileURL: localFileURL,
                )
                await didResolveCover(key)
                self?.finishLoad(forKey: key, token: token, generation: generation, resolved: resolved)
                return resolved?.image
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
        guard isCurrent(startGeneration, forKey: key) else { return cachedImage(forKey: key) }
        return result
    }

    /// Loads the remote cover without credentials. Prefer `loadCover(bookId:imageTag:localFileURL:remoteRequest:)`.
    public func loadCover(bookId: String, imageTag: String?, localFileURL: URL?, remoteURL: URL?) async -> UIImage? {
        await loadCover(
            bookId: bookId,
            imageTag: imageTag,
            localFileURL: localFileURL,
            remoteRequest: remoteURL.map { URLRequest(url: $0) },
        )
    }

    /// Back-compat convenience. Prefer `loadCover(bookId:imageTag:localFileURL:remoteRequest:)`.
    public func loadCover(for item: MangaItem, jellyfinClient: JellyfinClient, localFileURL: URL?) async -> UIImage? {
        let remoteRequest = item.jellyfinItemId
            .flatMap { jellyfinClient.coverImageURLRequest(itemId: $0, tag: item.primaryImageTag) }
        return await loadCover(
            bookId: item.id,
            imageTag: item.primaryImageTag,
            localFileURL: localFileURL,
            remoteRequest: remoteRequest,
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

    /// The only place where a load publishes its result.
    private func finishLoad(forKey key: String, token: UUID, generation: UInt64, resolved: ResolvedCover?) {
        if inFlight[key]?.token == token { inFlight[key] = nil }
        guard let resolved, isCurrent(generation, forKey: key) else { return }
        storeInMemory(resolved.image, forKey: key)
        if !resolved.isOnDisk, !Task.isCancelled {
            storeOnDisk(resolved.image, forKey: key, generation: generation)
        }
    }

    private struct ResolvedCover: Sendable {
        let image: UIImage
        /// The image came from the disk cache, so it needs no new disk copy.
        var isOnDisk = false
    }

    /// Runs entirely off the main actor (nonisolated async): disk lookups and EPUB extraction never block the UI.
    /// Cancellation of the shared task propagates into each step. Leaves publishing the result to `finishLoad`.
    private nonisolated static func resolveCover(
        pipeline: ImagePipeline,
        placeholderRequest: ImageRequest,
        remoteRequest: ImageRequest?,
        localFileURL: URL?,
    ) async -> ResolvedCover? {
        // 1. Nuke disk cache.
        if let disk = pipeline.cache.cachedImage(for: placeholderRequest, caches: [.disk])?.image {
            return ResolvedCover(image: disk, isOnDisk: true)
        }
        if Task.isCancelled { return nil }

        // 2. Local EPUB: down-sampled fast extraction (no document cache pollution, no full-resolution decode).
        if let localFileURL, FileManager.default.fileExists(atPath: localFileURL.path),
           let extracted = EPUBParser.extractCoverImageFast(from: localFileURL, maxPixelDimension: localCoverMaxPixel)
        {
            return ResolvedCover(image: extracted)
        }
        if Task.isCancelled { return nil }

        // 3. Remote Jellyfin artwork via the pipeline.
        guard let remoteRequest, let image = try? await pipeline.image(for: remoteRequest) else { return nil }
        return ResolvedCover(image: image)
    }

    // MARK: - Maintenance

    /// Whether work on `key` that started at `generation` may still publish its result.
    private func isCurrent(_ generation: UInt64, forKey key: String) -> Bool {
        generation >= max(clearedGeneration, invalidatedKeys[key] ?? 0)
    }

    /// Makes running work on `key` stale. Later callers start a new load.
    private func invalidate(_ key: String) {
        generation &+= 1
        invalidatedKeys[key] = generation
        inFlight[key] = nil
    }

    public func removeCover(bookId: String, imageTag: String?) {
        let key = Self.cacheKey(bookId: bookId, imageTag: imageTag)
        invalidate(key)
        decodedCovers.removeObject(forKey: key as NSString)
        pipeline.cache.removeCachedImage(for: request(forKey: key))
    }

    /// Drops decoded covers; they are read from disk again when needed.
    public func clearMemoryCache() {
        decodedCovers.removeAllObjects()
        ImageCache.shared.removeAll()
    }

    /// Forgets everything that was loaded for the previous account and closes its connections.
    public func resetForSessionChange() {
        clearAll()
        let previous = pipeline
        pipeline = Self.makePipeline(diskCache: diskCache, sessionConfiguration: sessionConfiguration)
        previous.invalidate()
        (previous.configuration.dataLoader as? DataLoader)?.session.invalidateAndCancel()
    }

    /// Returns once all pending removals reached the disk.
    func flushDiskCache() {
        diskCache?.flush()
    }

    public func clearAll() {
        generation &+= 1
        clearedGeneration = generation
        invalidatedKeys.removeAll()
        for entry in inFlight.values { entry.task.cancel() }
        inFlight.removeAll()
        decodedCovers.removeAllObjects()
        pipeline.cache.removeAll()
    }
}
