import Foundation
import ImageIO
import SwiftSoup
import UIKit
import ZIPFoundation
import os

public enum EPUBParserError: LocalizedError {
    case unreadableArchive
    case missingContainer
    case missingOPF
    case emptyBook

    public var errorDescription: String? {
        switch self {
        case .unreadableArchive: return ShioriL10n.text("EPUB / ZIP アーカイブを開けませんでした。")
        case .missingContainer: return ShioriL10n.text("EPUB の container.xml が見つかりませんでした。")
        case .missingOPF: return ShioriL10n.text("EPUB のパッケージ定義 (.opf) が読み込めませんでした。")
        case .emptyBook: return ShioriL10n.text("この書籍に表示可能なページが見つかりませんでした。")
        }
    }
}

public struct EPUBTOCEntry: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let title: String
    public let pageIndex: Int

    public init(title: String, pageIndex: Int) {
        self.title = title
        self.pageIndex = pageIndex
    }
}

public enum EPUBPageContent: Hashable, Sendable {
    case image(archivePath: String)
    case text(title: String?, body: String)
}

public struct EPUBPage: Identifiable, Hashable, Sendable {
    public let id: Int
    public let content: EPUBPageContent
    public let sourceHref: String?
    public let spreadHint: String?

    public init(id: Int, content: EPUBPageContent, sourceHref: String?, spreadHint: String?) {
        self.id = id
        self.content = content
        self.sourceHref = sourceHref
        self.spreadHint = spreadHint
    }
}

public struct EPUBMetadata: Sendable {
    public var title: String?
    public var author: String?
    public var language: String?
    public var pageProgressionDirection: ReadingDirection?
    public var isFixedLayout: Bool
    public var coverImagePath: String?

    public init(
        title: String? = nil,
        author: String? = nil,
        language: String? = nil,
        pageProgressionDirection: ReadingDirection? = nil,
        isFixedLayout: Bool = false,
        coverImagePath: String? = nil
    ) {
        self.title = title
        self.author = author
        self.language = language
        self.pageProgressionDirection = pageProgressionDirection
        self.isFixedLayout = isFixedLayout
        self.coverImagePath = coverImagePath
    }
}

// MARK: - Support types

/// Cached decoded bitmap together with the max-pixel request it satisfied.
private final class CachedImage {
    let image: UIImage
    let requestedMaxPixel: Int

    init(image: UIImage, requestedMaxPixel: Int) {
        self.image = image
        self.requestedMaxPixel = requestedMaxPixel
    }
}

/// Identifies one logical decode request so concurrent callers can share a single in-flight task.
fileprivate struct LoadKey: Hashable {
    enum Tier: Hashable {
        case page
        case hiRes
        case thumbnail
    }

    let index: Int
    let maxPixel: Int
    let tier: Tier
}

private struct WideState {
    var indices = Set<Int>()
    var isComplete = false
}

private struct PrefixReadComplete: Error {}

/// Small pool of independent `Archive` handles (each guarded by exclusivity of checkout) so the page the user is
/// looking at never queues behind thumbnail / prefetch / header-scan extraction on a single file handle.
private final class ArchivePool: @unchecked Sendable {
    private let url: URL
    private let condition = NSCondition()
    private var idle: [Archive]
    private var created: Int
    private var maxCount: Int

    init(url: URL, primary: Archive, maxCount: Int = 3) {
        self.url = url
        self.idle = [primary]
        self.created = 1
        self.maxCount = max(1, maxCount)
    }

    /// Foreground work may take any handle; background work always leaves one handle free for the foreground.
    func withArchive<T>(isForeground: Bool, _ body: (Archive) -> T) -> T {
        let archive = acquire(isForeground: isForeground)
        defer { release(archive) }
        return body(archive)
    }

    private func acquire(isForeground: Bool) -> Archive {
        condition.lock()
        defer { condition.unlock() }
        while true {
            let inUse = created - idle.count
            let limit = isForeground ? maxCount : max(1, maxCount - 1)
            if inUse < limit {
                if let archive = idle.popLast() {
                    return archive
                }
                if created < maxCount {
                    if let archive = try? Archive(url: url, accessMode: .read) {
                        created += 1
                        return archive
                    }
                    // Could not open an additional handle; settle for what exists.
                    maxCount = created
                    continue
                }
            }
            condition.wait()
        }
    }

    private func release(_ archive: Archive) {
        condition.lock()
        idle.append(archive)
        condition.signal()
        condition.unlock()
    }
}

// MARK: - Persistent structure cache

struct EPUBFileFingerprint: Sendable {
    let name: String
    let size: Int64
    let modifiedAt: Double

    init?(url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize else { return nil }
        self.name = url.lastPathComponent
        self.size = Int64(size)
        self.modifiedAt = (values.contentModificationDate ?? .distantPast).timeIntervalSince1970
    }

    var cacheFileName: String {
        let key = "\(name)|\(size)|\(Int64(modifiedAt * 1000))"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16) + ".json"
    }
}

private struct EPUBMetaRecord: Codable {
    static let currentVersion = 1

    struct PageRecord: Codable {
        var imagePath: String?
        var textTitle: String?
        var textBody: String?
        var isText: Bool
        var href: String?
        var hint: String?
    }

    struct TOCRecord: Codable {
        var title: String
        var pageIndex: Int
    }

    var version: Int
    var fileSize: Int64
    var modifiedAt: Double
    var title: String?
    var author: String?
    var language: String?
    var direction: String?
    var isFixedLayout: Bool
    var coverImagePath: String?
    var coverPageIndex: Int?
    var pages: [PageRecord]
    var toc: [TOCRecord]
    /// `nil` until the header-only spread scan has completed for this file.
    var widePageIndices: [Int]?
    /// Width / height per page; 0 when unknown.
    var aspectRatios: [Double]?
}

private enum EPUBMetaStore {
    static let maxEntries = 400

    static var directory: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("ShioriEPUBMeta", isDirectory: true)
    }

    static func load(fingerprint: EPUBFileFingerprint) -> EPUBMetaRecord? {
        guard let dir = directory else { return nil }
        let file = dir.appendingPathComponent(fingerprint.cacheFileName)
        guard let data = try? Data(contentsOf: file),
              let record = try? JSONDecoder().decode(EPUBMetaRecord.self, from: data),
              record.version == EPUBMetaRecord.currentVersion,
              record.fileSize == fingerprint.size,
              abs(record.modifiedAt - fingerprint.modifiedAt) < 0.001,
              !record.pages.isEmpty else { return nil }
        return record
    }

    static func save(_ record: EPUBMetaRecord, fingerprint: EPUBFileFingerprint) {
        guard let dir = directory,
              let data = try? JSONEncoder().encode(record) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent(fingerprint.cacheFileName), options: .atomic)
        prune(directory: dir)
    }

    private static func prune(directory dir: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), files.count > maxEntries else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        for file in sorted.prefix(files.count - maxEntries + 100) {
            try? fm.removeItem(at: file)
        }
    }

    static func removeAll() {
        guard let dir = directory else { return }
        try? FileManager.default.removeItem(at: dir)
    }
}

// MARK: - Page loader

/// Serialises *bookkeeping only*; the heavy ZIP extraction / ImageIO decode runs in detached tasks so the actor is
/// never blocked. Provides in-flight de-duplication, foreground-over-background priority and prefetch generations.
fileprivate actor PageImageLoader {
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
        expectedGeneration: UInt64? = nil
    ) async -> UIImage? {
        if let existing = inflight[key] {
            if isForeground && existing.isPrefetch {
                // Adopt the prefetch decode so a later prefetch-plan change cannot cancel it under a visible page.
                inflight[key] = Inflight(task: existing.task, isPrefetch: false)
            }
            return await existing.task.value
        }
        if let expectedGeneration, expectedGeneration != generation { return nil }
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
                if Task.isCancelled { return }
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

// MARK: - Document

/// Loaded EPUB (or CBZ/ZIP fallback) document backed by MIT-licensed `ZIPFoundation` and `SwiftSoup`.
///
/// Thread-safety model: all stored properties are immutable after `init` except the lock-protected
/// caches (`NSCache`, `wideState`, `aspectState`, `prefetchGeneration`, `loaderBox`). ZIP file handles are
/// only touched through `ArchivePool`, which hands each `Archive` to exactly one caller at a time.
public final class EPUBDocument: @unchecked Sendable {
    public let url: URL
    public let metadata: EPUBMetadata
    public let pages: [EPUBPage]
    public let toc: [EPUBTOCEntry]
    /// Index of the page whose image is the book cover (when the cover is part of the spine).
    public let coverPageIndex: Int?
    private let sortedTOC: [EPUBTOCEntry]

    private let pool: ArchivePool
    private let entryLookup: [String: Entry]
    private let fingerprint: EPUBFileFingerprint?

    private let imageCache = NSCache<NSNumber, CachedImage>()
    private let hiResCache = NSCache<NSNumber, CachedImage>()
    private let thumbnailCache = NSCache<NSNumber, CachedImage>()

    private let wideState = OSAllocatedUnfairLock(initialState: WideState())
    private let aspectState = OSAllocatedUnfairLock(initialState: [Int: CGFloat]())
    private let prefetchGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let loaderBox = OSAllocatedUnfairLock<PageImageLoader?>(initialState: nil)

    /// Pages wider than `height * threshold` are treated as single-page spreads (見開き).
    public static let wideAspectThreshold: CGFloat = 1.15

    private static let extractBufferSize = 262_144
    private static let headerReadSteps = [65_536, 524_288]
    private static let defaultMaxPixelStore = OSAllocatedUnfairLock<CGFloat>(initialState: 2600)

    /// Default longest-side pixel limit for page bitmaps. `PageCurlContainer` sets this from the screen's native
    /// resolution when the reader appears; use `loadPageImage(at:maxPixelDimension:)` with a larger value for zoom.
    public static var defaultPageMaxPixelDimension: CGFloat {
        get { defaultMaxPixelStore.withLock { $0 } }
        set { defaultMaxPixelStore.withLock { $0 = min(max(newValue, 1200), 4096) } }
    }

    init(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        metadata: EPUBMetadata,
        pages: [EPUBPage],
        toc: [EPUBTOCEntry],
        coverPageIndex: Int? = nil,
        fingerprint: EPUBFileFingerprint? = nil,
        wideIndices: Set<Int>? = nil,
        aspectRatios: [Int: CGFloat] = [:]
    ) {
        self.url = url
        self.pool = ArchivePool(url: url, primary: archive)
        self.entryLookup = entryLookup
        self.metadata = metadata
        self.pages = pages
        self.toc = toc
        self.coverPageIndex = coverPageIndex
        self.fingerprint = fingerprint
        self.sortedTOC = toc.sorted(by: { $0.pageIndex < $1.pageIndex })
        self.wideState.withLock {
            if let wideIndices {
                $0.indices = wideIndices
                $0.isComplete = true
            }
        }
        self.aspectState.withLock { $0 = aspectRatios }

        imageCache.countLimit = 16
        imageCache.totalCostLimit = 192 * 1024 * 1024
        hiResCache.countLimit = 2
        hiResCache.totalCostLimit = 128 * 1024 * 1024
        thumbnailCache.countLimit = 90
        thumbnailCache.totalCostLimit = 32 * 1024 * 1024
    }

    deinit {
        let box = loaderBox.withLock { $0 }
        if let box {
            Task.detached { await box.cancelAll() }
        }
    }

    public var pageCount: Int { pages.count }

    public var isImageBasedManga: Bool {
        pages.contains {
            if case .image = $0.content { return true }
            return false
        }
    }

    private var loader: PageImageLoader {
        loaderBox.withLock { box in
            if let box { return box }
            let created = PageImageLoader(document: self)
            box = created
            return created
        }
    }

    // MARK: Extraction

    private func lookupEntry(_ archivePath: String) -> Entry? {
        let normalized = EPUBParser.normalizePath(archivePath)
        return entryLookup[normalized] ?? entryLookup[normalized.lowercased()]
    }

    private func extractData(at archivePath: String, isForeground: Bool) -> Data? {
        guard let entry = lookupEntry(archivePath) else { return nil }
        return pool.withArchive(isForeground: isForeground) { archive in
            var output = Data()
            output.reserveCapacity(min(Int(clamping: entry.uncompressedSize), 64 << 20))
            do {
                _ = try archive.extract(entry, bufferSize: Self.extractBufferSize, skipCRC32: true) { chunk in
                    output.append(chunk)
                }
                return output
            } catch {
                return nil
            }
        }
    }

    /// Reads only the first `limit` bytes of an entry (enough for image headers) and aborts extraction early.
    private func extractPrefix(at archivePath: String, limit: Int, isForeground: Bool) -> (data: Data, isComplete: Bool)? {
        guard let entry = lookupEntry(archivePath) else { return nil }
        return pool.withArchive(isForeground: isForeground) { archive in
            var output = Data()
            output.reserveCapacity(limit)
            do {
                _ = try archive.extract(entry, bufferSize: 65_536, skipCRC32: true) { chunk in
                    output.append(chunk)
                    if output.count >= limit { throw PrefixReadComplete() }
                }
                return (output, true)
            } catch is PrefixReadComplete {
                return (output, output.count >= Int(clamping: entry.uncompressedSize))
            } catch {
                return nil
            }
        }
    }

    // MARK: Cover

    public func coverImage() -> UIImage? {
        if let coverPath = metadata.coverImagePath,
           let data = extractData(at: coverPath, isForeground: true),
           let decoded = Self.decodeImage(from: data, maxPixelDimension: Self.defaultPageMaxPixelDimension) {
            return decoded.image
        }
        return pageImage(at: 0)
    }

    // MARK: Page images

    private func cache(for tier: LoadKey.Tier) -> NSCache<NSNumber, CachedImage> {
        switch tier {
        case .page: return imageCache
        case .hiRes: return hiResCache
        case .thumbnail: return thumbnailCache
        }
    }

    private func cachedImage(for key: LoadKey) -> UIImage? {
        guard let hit = cache(for: key.tier).object(forKey: NSNumber(value: key.index)),
              hit.requestedMaxPixel >= key.maxPixel else { return nil }
        return hit.image
    }

    private func pageKey(index: Int, maxPixelDimension: CGFloat) -> LoadKey {
        let base = Int(Self.defaultPageMaxPixelDimension.rounded(.up))
        let wanted = Int(max(maxPixelDimension, 1).rounded(.up))
        if wanted <= base {
            return LoadKey(index: index, maxPixel: base, tier: .page)
        }
        let rounded = min(((wanted + 255) / 256) * 256, 4096)
        return LoadKey(index: index, maxPixel: rounded, tier: .hiRes)
    }

    /// Synchronous cache probe (default resolution tier only). Safe on the main thread.
    public func cachedPageImage(at index: Int) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        return imageCache.object(forKey: NSNumber(value: index))?.image
    }

    /// Cached image at the highest resolution currently available (zoom tier preferred).
    public func cachedBestPageImage(at index: Int) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        return hiResCache.object(forKey: NSNumber(value: index))?.image
            ?? imageCache.object(forKey: NSNumber(value: index))?.image
    }

    /// Decodes a page downsampled to `maxPixelDimension` (longest side, in pixels) off the caller's thread.
    /// Concurrent requests for the same page/size share one decode. `isForeground` requests (the visible page)
    /// are served ahead of prefetch and thumbnail work.
    public func loadPageImage(
        at index: Int,
        maxPixelDimension: CGFloat = EPUBDocument.defaultPageMaxPixelDimension,
        isForeground: Bool = true
    ) async -> UIImage? {
        guard pages.indices.contains(index), case .image = pages[index].content else { return nil }
        let key = pageKey(index: index, maxPixelDimension: maxPixelDimension)
        if let hit = cachedImage(for: key) { return hit }
        return await loader.load(key, isForeground: isForeground)
    }

    /// Asynchronous thumbnail decode (never competes with foreground page loads).
    public func loadThumbnail(at index: Int, maxDimension: CGFloat = 240) async -> UIImage? {
        guard pages.indices.contains(index), case .image = pages[index].content else { return nil }
        let key = LoadKey(index: index, maxPixel: Int(max(maxDimension, 1).rounded(.up)), tier: .thumbnail)
        if let hit = cachedImage(for: key) { return hit }
        return await loader.load(key, isForeground: false)
    }

    public func prefetchPages(around index: Int, radius: Int = 2) {
        let lower = max(0, index - 1)
        let upper = min(pages.count - 1, index + radius)
        guard lower <= upper else {
            prefetchPages([])
            return
        }
        var ordered: [Int] = []
        if index + 1 <= upper { ordered.append(contentsOf: (index + 1)...upper) }
        ordered.append(contentsOf: (lower...min(index, upper)).reversed())
        prefetchPages(ordered)
    }

    /// Replaces the prefetch plan with `indices` (highest priority first). Anything previously queued or decoding
    /// in the background that is not listed again is cancelled immediately.
    public func prefetchPages(_ indices: [Int]) {
        let generation = prefetchGeneration.withLock { value -> UInt64 in
            value &+= 1
            return value
        }
        var seen = Set<Int>()
        let keys: [LoadKey] = indices.compactMap { index in
            guard pages.indices.contains(index),
                  case .image = pages[index].content,
                  seen.insert(index).inserted else { return nil }
            let key = pageKey(index: index, maxPixelDimension: Self.defaultPageMaxPixelDimension)
            return cachedImage(for: key) == nil ? key : nil
        }
        let loader = self.loader
        Task.detached(priority: .utility) {
            await loader.prefetch(keys: keys, generation: generation)
        }
    }

    public func cancelPrefetch() {
        prefetchPages([])
    }

    /// Drops decoded bitmaps and cancels pending work. Call when the reader closes or on memory pressure.
    public func clearImageCaches() {
        let box = loaderBox.withLock { $0 }
        if let box {
            Task.detached { await box.cancelAll() }
        }
        imageCache.removeAllObjects()
        hiResCache.removeAllObjects()
        thumbnailCache.removeAllObjects()
    }

    /// Blocking decode used by the loader and by the legacy synchronous API.
    fileprivate func decodeBlocking(key: LoadKey, isForeground: Bool) -> UIImage? {
        if Task.isCancelled { return nil }
        guard pages.indices.contains(key.index),
              case .image(let archivePath) = pages[key.index].content else { return nil }
        if let hit = cachedImage(for: key) { return hit }
        guard let data = extractData(at: archivePath, isForeground: isForeground),
              !Task.isCancelled,
              let decoded = Self.decodeImage(from: data, maxPixelDimension: CGFloat(key.maxPixel)) else { return nil }
        if Task.isCancelled { return nil }

        if let source = decoded.sourceSize {
            noteSourceSize(source, at: key.index)
        }
        let cgImage = decoded.image.cgImage
        let cost = (cgImage?.width ?? Int(decoded.image.size.width)) * (cgImage?.height ?? Int(decoded.image.size.height)) * 4
        cache(for: key.tier).setObject(
            CachedImage(image: decoded.image, requestedMaxPixel: key.maxPixel),
            forKey: NSNumber(value: key.index),
            cost: cost
        )
        return decoded.image
    }

    /// Synchronous decode (prefer `loadPageImage`). Blocks the calling thread; never call from the main thread
    /// unless `cachedPageImage(at:)` already hit.
    public func pageImage(at index: Int) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        if let cached = imageCache.object(forKey: NSNumber(value: index)) {
            return cached.image
        }
        return decodeBlocking(key: pageKey(index: index, maxPixelDimension: 0), isForeground: true)
    }

    public func thumbnailImage(at index: Int, maxDimension: CGFloat = 240) -> UIImage? {
        guard pages.indices.contains(index) else { return nil }
        let key = LoadKey(index: index, maxPixel: Int(max(maxDimension, 1).rounded(.up)), tier: .thumbnail)
        if let hit = cachedImage(for: key) { return hit }
        return decodeBlocking(key: key, isForeground: false)
    }

    // MARK: Aspect ratio & spreads

    private func noteSourceSize(_ size: CGSize, at index: Int) {
        guard size.width > 0, size.height > 0 else { return }
        aspectState.withLock { $0[index] = size.width / size.height }
        if size.width > size.height * Self.wideAspectThreshold {
            wideState.withLock { $0.indices.insert(index) }
        }
    }

    /// Width / height of the page's source image when already known (decoded earlier, header-scanned, or restored
    /// from the persistent cache). Use it to reserve Webtoon cell heights before decoding.
    public func pageAspectRatio(at index: Int) -> CGFloat? {
        guard pages.indices.contains(index) else { return nil }
        if let known = aspectState.withLock({ $0[index] }) { return known }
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

    /// Synchronous header-only scan (kept for source compatibility).
    public func detectWidePageIndices() -> Set<Int> {
        scanWideBlocking(onBatchFound: nil)
    }

    /// Determines spread (見開き) pages by reading only the first ~64 KB of each image entry and asking ImageIO for
    /// pixel dimensions — no bitmap decode. Results (and per-page aspect ratios) are persisted so later opens are
    /// instant. `onBatchFound` receives *newly discovered* wide indices in batches; the return value is the full set.
    /// Cancelling the calling task stops the scan promptly.
    public func detectWidePageIndicesHeaderOnly(
        onBatchFound: (@Sendable (Set<Int>) -> Void)? = nil
    ) async -> Set<Int> {
        let state = wideState.withLock { $0 }
        if state.isComplete {
            let all = knownWidePageIndices()
            if !all.isEmpty { onBatchFound?(all) }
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

    private func scanWideBlocking(onBatchFound: (@Sendable (Set<Int>) -> Void)?) -> Set<Int> {
        if wideState.withLock({ $0.isComplete }) {
            return knownWidePageIndices()
        }

        var found = wideState.withLock { $0.indices }
        var pendingBatch = Set<Int>()

        for page in pages where hasWideHint(page) { found.insert(page.id) }
        if !found.isEmpty { onBatchFound?(found) }

        var processed = 0
        for page in pages {
            if Task.isCancelled {
                if !pendingBatch.isEmpty { onBatchFound?(pendingBatch) }
                return found
            }
            guard case .image(let archivePath) = page.content else { continue }
            if aspectState.withLock({ $0[page.id] }) == nil, let size = readHeaderSize(archivePath: archivePath) {
                noteSourceSize(size, at: page.id)
            }
            if let ratio = aspectState.withLock({ $0[page.id] }), ratio > Self.wideAspectThreshold,
               found.insert(page.id).inserted {
                pendingBatch.insert(page.id)
            }
            processed += 1
            if processed % 24 == 0, !pendingBatch.isEmpty {
                onBatchFound?(pendingBatch)
                pendingBatch.removeAll()
            }
        }
        if !pendingBatch.isEmpty { onBatchFound?(pendingBatch) }
        if Task.isCancelled { return found }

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
            if let size = Self.imageSize(from: result.data) { return size }
            if result.isComplete { return nil }
        }
        return nil
    }

    // MARK: Persistence

    private func makeMetaRecord() -> EPUBMetaRecord? {
        guard let fingerprint else { return nil }
        let wide = wideState.withLock { $0 }
        let aspects = aspectState.withLock { $0 }
        var ratios = [Double](repeating: 0, count: pages.count)
        for (index, value) in aspects where ratios.indices.contains(index) {
            ratios[index] = Double(value)
        }
        return EPUBMetaRecord(
            version: EPUBMetaRecord.currentVersion,
            fileSize: fingerprint.size,
            modifiedAt: fingerprint.modifiedAt,
            title: metadata.title,
            author: metadata.author,
            language: metadata.language,
            direction: metadata.pageProgressionDirection?.rawValue,
            isFixedLayout: metadata.isFixedLayout,
            coverImagePath: metadata.coverImagePath,
            coverPageIndex: coverPageIndex,
            pages: pages.map { page in
                switch page.content {
                case .image(let path):
                    return .init(imagePath: path, textTitle: nil, textBody: nil, isText: false, href: page.sourceHref, hint: page.spreadHint)
                case .text(let title, let body):
                    return .init(imagePath: nil, textTitle: title, textBody: body, isText: true, href: page.sourceHref, hint: page.spreadHint)
                }
            },
            toc: toc.map { .init(title: $0.title, pageIndex: $0.pageIndex) },
            widePageIndices: wide.isComplete ? wide.indices.sorted() : nil,
            aspectRatios: ratios
        )
    }

    fileprivate func persistMeta() {
        guard let fingerprint, let record = makeMetaRecord() else { return }
        EPUBMetaStore.save(record, fingerprint: fingerprint)
    }

    fileprivate static func restore(
        record: EPUBMetaRecord,
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        fingerprint: EPUBFileFingerprint
    ) -> EPUBDocument {
        let pages = record.pages.enumerated().map { index, item -> EPUBPage in
            let content: EPUBPageContent = item.isText
                ? .text(title: item.textTitle, body: item.textBody ?? "")
                : .image(archivePath: item.imagePath ?? "")
            return EPUBPage(id: index, content: content, sourceHref: item.href, spreadHint: item.hint)
        }
        let metadata = EPUBMetadata(
            title: record.title,
            author: record.author,
            language: record.language,
            pageProgressionDirection: record.direction.flatMap(ReadingDirection.init(rawValue:)),
            isFixedLayout: record.isFixedLayout,
            coverImagePath: record.coverImagePath
        )
        var aspects: [Int: CGFloat] = [:]
        for (index, value) in (record.aspectRatios ?? []).enumerated() where value > 0 {
            aspects[index] = CGFloat(value)
        }
        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: record.toc.map { EPUBTOCEntry(title: $0.title, pageIndex: $0.pageIndex) },
            coverPageIndex: record.coverPageIndex,
            fingerprint: fingerprint,
            wideIndices: record.widePageIndices.map(Set.init),
            aspectRatios: aspects
        )
    }

    // MARK: TOC

    public func chapterTitle(forPage index: Int) -> String? {
        var current: String?
        for entry in sortedTOC {
            if entry.pageIndex <= index {
                current = entry.title
            } else {
                break
            }
        }
        return current
    }

    // MARK: ImageIO helpers

    /// Decodes and downsamples (never upscales) with `kCGImageSourceShouldCacheImmediately`, so the expensive
    /// decode happens on the calling (background) thread instead of at first draw on the main thread.
    fileprivate static func decodeImage(
        from data: Data,
        maxPixelDimension: CGFloat
    ) -> (image: UIImage, sourceSize: CGSize?)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            guard let image = UIImage(data: data) else { return nil }
            return (image, image.size)
        }
        let sourceSize = orientedSize(of: source)
        var target = Int(max(maxPixelDimension, 1).rounded(.up))
        if let sourceSize {
            target = min(target, max(Int(max(sourceSize.width, sourceSize.height)), 1))
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: target
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return (UIImage(cgImage: cgImage), sourceSize)
        }
        guard let image = UIImage(data: data) else { return nil }
        return (image, sourceSize ?? image.size)
    }

    fileprivate static func imageSize(from data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return orientedSize(of: source)
    }

    private static func orientedSize(of source: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }
}

/// EPUB 2/3 & image-archive parser powered by `ZIPFoundation` (MIT) and `SwiftSoup` (MIT).
public enum EPUBParser {
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic"]
    private static let documentCache: NSCache<NSString, EPUBDocument> = {
        let cache = NSCache<NSString, EPUBDocument>()
        cache.countLimit = 4
        return cache
    }()

    /// Evicts any cached open `EPUBDocument` for `url` (call after replacing an EPUB file in place).
    public static func evictCachedDocument(for url: URL) {
        let key = url.standardizedFileURL.path as NSString
        documentCache.removeObject(forKey: key)
    }

    private static let fastImgSrcRegex = try! NSRegularExpression(
        pattern: #"<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive]
    )
    private static let fastSvgImageHrefRegex = try! NSRegularExpression(
        pattern: #"<image\b[^>]*?\b(?:xlink:)?href\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive]
    )
    private static let fastViewportRegex = try! NSRegularExpression(
        pattern: #"<meta\b[^>]*?\bname\s*=\s*["']viewport["'][^>]*?\bcontent\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive]
    )
    private static let viewportWidthRegex = try! NSRegularExpression(
        pattern: #"width\s*=\s*(\d+(?:\.\d+)?)"#,
        options: [.caseInsensitive]
    )
    private static let viewportHeightRegex = try! NSRegularExpression(
        pattern: #"height\s*=\s*(\d+(?:\.\d+)?)"#,
        options: [.caseInsensitive]
    )

    private static func fastExtractImageSources(from html: String) -> [String] {
        let range = NSRange(html.startIndex..., in: html)
        var sources: [String] = []
        for match in fastImgSrcRegex.matches(in: html, options: [], range: range) where match.numberOfRanges > 1 {
            if let r = Range(match.range(at: 1), in: html) {
                sources.append(String(html[r]))
            }
        }
        for match in fastSvgImageHrefRegex.matches(in: html, options: [], range: range) where match.numberOfRanges > 1 {
            if let r = Range(match.range(at: 1), in: html) {
                sources.append(String(html[r]))
            }
        }
        return sources
    }

    private static func fastHasWideViewport(in html: String) -> Bool {
        let range = NSRange(html.startIndex..., in: html)
        guard let vpMatch = fastViewportRegex.firstMatch(in: html, options: [], range: range),
              vpMatch.numberOfRanges > 1,
              let contentRange = Range(vpMatch.range(at: 1), in: html) else {
            return false
        }
        let content = String(html[contentRange])
        let cRange = NSRange(content.startIndex..., in: content)
        guard let wMatch = viewportWidthRegex.firstMatch(in: content, options: [], range: cRange),
              let hMatch = viewportHeightRegex.firstMatch(in: content, options: [], range: cRange),
              let wRange = Range(wMatch.range(at: 1), in: content),
              let hRange = Range(hMatch.range(at: 1), in: content),
              let w = Double(content[wRange]),
              let h = Double(content[hRange]),
              h > 0 else {
            return false
        }
        return w > h * 1.18
    }

    /// Opens an EPUB with an in-memory cache (up to 4 recently read books) so reopening skips ZIP/XHTML re-parsing.
    public static func openCached(url: URL) throws -> EPUBDocument {
        let key = url.standardizedFileURL.path as NSString
        if let cached = documentCache.object(forKey: key) {
            return cached
        }
        let doc = try open(url: url)
        documentCache.setObject(doc, forKey: key)
        return doc
    }

    public static func clearDocumentCache() {
        documentCache.removeAllObjects()
    }

    /// Removes the persisted structure cache (`Caches/ShioriEPUBMeta/`). Safe to call at any time.
    public static func clearPersistentMetaCache() {
        EPUBMetaStore.removeAll()
    }

    public static func open(url: URL) throws -> EPUBDocument {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw EPUBParserError.unreadableArchive
        }

        var entryLookup: [String: Entry] = [:]
        var allPaths: [String] = []
        for entry in archive where entry.type == .file {
            let norm = normalizePath(entry.path)
            entryLookup[norm] = entry
            entryLookup[norm.lowercased()] = entry
            allPaths.append(norm)
        }

        // Persistent structure cache: skip every XHTML / OPF / nav parse on repeat opens.
        let fingerprint = EPUBFileFingerprint(url: url)
        if let fingerprint, let record = EPUBMetaStore.load(fingerprint: fingerprint) {
            return EPUBDocument.restore(
                record: record,
                url: url,
                archive: archive,
                entryLookup: entryLookup,
                fingerprint: fingerprint
            )
        }

        let document: EPUBDocument
        if entryLookup["META-INF/container.xml"] != nil || entryLookup["meta-inf/container.xml"] != nil {
            document = try parseEPUB(url: url, archive: archive, entryLookup: entryLookup, allPaths: allPaths, fingerprint: fingerprint)
        } else {
            document = try parseImageArchiveFallback(url: url, archive: archive, entryLookup: entryLookup, allPaths: allPaths, fingerprint: fingerprint)
        }
        document.persistMeta()
        return document
    }

    // MARK: Fast cover extraction

    /// Extracts only the cover image: reads `container.xml` -> OPF -> cover entry (or the first image of a CBZ) and
    /// decodes it with ImageIO at no more than `maxPixelDimension`. Parses no spine XHTML, uses no document cache.
    public static func extractCoverImageFast(from url: URL, maxPixelDimension: CGFloat = 600) -> UIImage? {
        guard let archive = try? Archive(url: url, accessMode: .read) else { return nil }

        var entryLookup: [String: Entry] = [:]
        var imagePaths: [String] = []
        for entry in archive where entry.type == .file {
            let norm = normalizePath(entry.path)
            entryLookup[norm] = entry
            entryLookup[norm.lowercased()] = entry
            if isImagePath(norm), !norm.lowercased().contains("__macosx"),
               !(norm as NSString).lastPathComponent.hasPrefix(".") {
                imagePaths.append(norm)
            }
        }

        func decode(_ path: String) -> UIImage? {
            let norm = normalizePath(path)
            guard let entry = entryLookup[norm] ?? entryLookup[norm.lowercased()] else { return nil }
            var data = Data()
            data.reserveCapacity(min(Int(clamping: entry.uncompressedSize), 64 << 20))
            guard (try? archive.extract(entry, bufferSize: 262_144, skipCRC32: true) { data.append($0) }) != nil else {
                return nil
            }
            return EPUBDocument.decodeImage(from: data, maxPixelDimension: maxPixelDimension)?.image
        }

        let hasContainer = entryLookup["META-INF/container.xml"] != nil || entryLookup["meta-inf/container.xml"] != nil
        if hasContainer, let coverPath = fastCoverPath(archive: archive, lookup: entryLookup), let image = decode(coverPath) {
            return image
        }
        // CBZ / broken EPUB: first image in natural order.
        let sorted = imagePaths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for path in sorted.prefix(3) {
            if let image = decode(path) { return image }
        }
        return nil
    }

    /// OPF-only cover lookup (no spine XHTML parsing).
    private static func fastCoverPath(archive: Archive, lookup: [String: Entry]) -> String? {
        guard let containerXML = extractString(from: archive, lookup: lookup, path: "META-INF/container.xml"),
              let containerDoc = try? SwiftSoup.parse(containerXML, "", Parser.xmlParser()),
              let opfRawPath = try? containerDoc.select("rootfile[full-path]").first()?.attr("full-path"),
              !opfRawPath.isEmpty else { return nil }
        let normalizedOPF = normalizePath(opfRawPath)
        guard let opfXML = extractString(from: archive, lookup: lookup, path: normalizedOPF),
              let opfDoc = try? SwiftSoup.parse(opfXML, "", Parser.xmlParser()) else { return nil }
        let opfDir = (normalizedOPF as NSString).deletingLastPathComponent

        var coverMetaId: String?
        if let metaNodes = try? opfDoc.select("metadata > meta").array() {
            for meta in metaNodes where ((try? meta.attr("name").lowercased()) ?? "") == "cover" {
                let content = (try? meta.attr("content")) ?? ""
                if !content.isEmpty { coverMetaId = content }
            }
        }
        var firstImageHref: String?
        var coverByProperty: String?
        var coverByMeta: String?
        var coverByName: String?
        if let items = try? opfDoc.select("manifest > item").array() {
            for el in items {
                guard let href = try? el.attr("href"), !href.isEmpty else { continue }
                let id = (try? el.attr("id")) ?? ""
                let mediaType = (try? el.attr("media-type")) ?? ""
                let props = (try? el.attr("properties")) ?? ""
                let isImage = mediaType.hasPrefix("image/") || isImagePath(href)
                guard isImage else { continue }
                if props.contains("cover-image") { coverByProperty = coverByProperty ?? href }
                if let coverMetaId, id == coverMetaId { coverByMeta = coverByMeta ?? href }
                if coverByName == nil, id.lowercased().contains("cover") || href.lowercased().contains("cover") {
                    coverByName = href
                }
                if firstImageHref == nil { firstImageHref = href }
            }
        }
        guard let href = coverByProperty ?? coverByMeta ?? coverByName ?? firstImageHref else { return nil }
        return resolveRelative(href, baseDir: opfDir)
    }

    private static func extractString(from archive: Archive, lookup: [String: Entry], path: String) -> String? {
        let norm = normalizePath(path)
        guard let entry = lookup[norm] ?? lookup[norm.lowercased()] else { return nil }
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    private static func parseEPUB(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        allPaths: [String],
        fingerprint: EPUBFileFingerprint?
    ) throws -> EPUBDocument {
        // 1. META-INF/container.xml via SwiftSoup XML parser
        guard let containerXML = extractString(from: archive, lookup: entryLookup, path: "META-INF/container.xml"),
              let containerDoc = try? SwiftSoup.parse(containerXML, "", Parser.xmlParser()),
              let opfRawPath = try? containerDoc.select("rootfile[full-path]").first()?.attr("full-path"),
              !opfRawPath.isEmpty else {
            throw EPUBParserError.missingContainer
        }

        let normalizedOPF = normalizePath(opfRawPath)
        guard let opfXML = extractString(from: archive, lookup: entryLookup, path: normalizedOPF),
              let opfDoc = try? SwiftSoup.parse(opfXML, "", Parser.xmlParser()) else {
            throw EPUBParserError.missingOPF
        }

        let opfDir = (normalizedOPF as NSString).deletingLastPathComponent

        // 2. Metadata via SwiftSoup CSS selectors
        let title = try? opfDoc.select("metadata > dc|title, metadata > title").first()?.text()
        let author = try? opfDoc.select("metadata > dc|creator, metadata > creator").first()?.text()
        let language = try? opfDoc.select("metadata > dc|language, metadata > language").first()?.text()

        var isFixedLayout = false
        var coverMetaId: String?
        if let metaNodes = try? opfDoc.select("metadata > meta").array() {
            for meta in metaNodes {
                let name = (try? meta.attr("name").lowercased()) ?? ""
                let property = (try? meta.attr("property").lowercased()) ?? ""
                let content = (try? meta.attr("content")) ?? ""
                let text = (try? meta.text().lowercased()) ?? ""

                if name == "cover", !content.isEmpty {
                    coverMetaId = content
                }
                if (name == "fixed-layout" && content.lowercased() == "true") ||
                    (property == "rendition:layout" && text == "pre-paginated") {
                    isFixedLayout = true
                }
            }
        }

        // 3. Manifest
        struct ManifestItem {
            let id: String
            let href: String
            let mediaType: String
            let properties: String
        }
        var manifest: [String: ManifestItem] = [:]
        if let items = try? opfDoc.select("manifest > item").array() {
            for el in items {
                guard let id = try? el.attr("id"), !id.isEmpty,
                      let href = try? el.attr("href"), !href.isEmpty else { continue }
                manifest[id] = ManifestItem(
                    id: id,
                    href: href,
                    mediaType: (try? el.attr("media-type")) ?? "",
                    properties: (try? el.attr("properties")) ?? ""
                )
            }
        }

        // 4. Spine & page-progression-direction (RTL / LTR)
        let spineEl = try? opfDoc.select("spine").first()
        let ppd = (try? spineEl?.attr("page-progression-direction").lowercased()) ?? ""
        let direction: ReadingDirection? = ppd == "rtl" ? .rtl : (ppd == "ltr" ? .ltr : nil)

        // Cover image path
        var coverPath: String?
        if let coverManifest = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            coverPath = resolveRelative(coverManifest.href, baseDir: opfDir)
        } else if let coverId = coverMetaId, let coverItem = manifest[coverId], coverItem.mediaType.hasPrefix("image/") {
            coverPath = resolveRelative(coverItem.href, baseDir: opfDir)
        }

        // 5. Build pages from spine using SwiftSoup HTML parsing for <img> & <svg><image>
        var pages: [EPUBPage] = []
        var hrefToFirstPage: [String: Int] = [:]

        if let itemrefs = try? opfDoc.select("spine > itemref").array() {
            for ref in itemrefs {
                guard let idref = try? ref.attr("idref"),
                      let manifestItem = manifest[idref] else { continue }
                let spreadHint = try? ref.attr("properties")
                let resolvedPath = resolveRelative(manifestItem.href, baseDir: opfDir)

                if hrefToFirstPage[resolvedPath] == nil {
                    hrefToFirstPage[resolvedPath] = pages.count
                }

                if manifestItem.mediaType.hasPrefix("image/") || isImagePath(resolvedPath) {
                    pages.append(EPUBPage(
                        id: pages.count,
                        content: .image(archivePath: resolvedPath),
                        sourceHref: resolvedPath,
                        spreadHint: spreadHint?.isEmpty == true ? nil : spreadHint
                    ))
                    continue
                }

                guard let htmlString = extractString(from: archive, lookup: entryLookup, path: resolvedPath) else {
                    continue
                }

                let xhtmlDir = (resolvedPath as NSString).deletingLastPathComponent
                let effectiveSpreadHint: String? = {
                    let base = spreadHint?.isEmpty == true ? nil : spreadHint
                    if fastHasWideViewport(in: htmlString) {
                        return base.map { "\($0) viewport-wide" } ?? "viewport-wide"
                    }
                    return base
                }()

                // Fast path for fixed-layout manga XHTML: extract <img> / <svg><image> via precompiled regex
                // (~50x faster than running 2x SwiftSoup DOM parses per page across 200+ pages).
                var imageRefs = fastExtractImageSources(from: htmlString)
                var htmlDoc: Document?
                if imageRefs.isEmpty {
                    htmlDoc = try? SwiftSoup.parse(htmlString)
                    if let doc = htmlDoc {
                        imageRefs = extractImageSources(from: doc)
                    }
                }
                let matchedImages = imageRefs
                    .map { resolveRelative($0, baseDir: xhtmlDir) }
                    .filter { entryLookup[$0] != nil || entryLookup[$0.lowercased()] != nil }

                if !matchedImages.isEmpty {
                    for imgPath in matchedImages {
                        pages.append(EPUBPage(
                            id: pages.count,
                            content: .image(archivePath: imgPath),
                            sourceHref: resolvedPath,
                            spreadHint: effectiveSpreadHint
                        ))
                    }
                } else {
                    let doc = htmlDoc ?? (try? SwiftSoup.parse(htmlString))
                    if let doc {
                        let bodyText = (try? doc.body()?.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if !bodyText.isEmpty {
                            let heading = (try? doc.select("h1, h2, title").first()?.text())
                            pages.append(EPUBPage(
                                id: pages.count,
                                content: .text(title: heading, body: bodyText),
                                sourceHref: resolvedPath,
                                spreadHint: effectiveSpreadHint
                            ))
                        }
                    }
                }
            }
        }

        // Fallback if spine had no resolved pages
        if pages.isEmpty {
            let fallbackImages = allPaths
                .filter { isImagePath($0) && !$0.lowercased().contains("__macosx") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for path in fallbackImages {
                pages.append(EPUBPage(id: pages.count, content: .image(archivePath: path), sourceHref: path, spreadHint: nil))
            }
        }

        guard !pages.isEmpty else {
            throw EPUBParserError.emptyBook
        }

        // 6. Table of Contents via SwiftSoup (EPUB 3 nav.xhtml or EPUB 2 toc.ncx)
        var tocEntries: [EPUBTOCEntry] = []
        if let navItem = manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navPath = resolveRelative(navItem.href, baseDir: opfDir)
            if let navHTML = extractString(from: archive, lookup: entryLookup, path: navPath),
               let navDoc = try? SwiftSoup.parse(navHTML),
               let links = try? navDoc.select("nav a[href], a[href]").array() {
                let navDir = (navPath as NSString).deletingLastPathComponent
                var seen = Set<String>()
                for link in links {
                    guard let href = try? link.attr("href"),
                          let linkTitle = try? link.text().trimmingCharacters(in: .whitespacesAndNewlines),
                          !linkTitle.isEmpty else { continue }
                    let target = resolveRelative(href, baseDir: navDir)
                    let key = "\(linkTitle)|\(target)"
                    if !seen.contains(key), let pageIdx = hrefToFirstPage[target] {
                        seen.insert(key)
                        tocEntries.append(EPUBTOCEntry(title: linkTitle, pageIndex: pageIdx))
                    }
                }
            }
        } else if let ncxItem = manifest.values.first(where: { $0.mediaType.contains("ncx") || $0.href.hasSuffix(".ncx") }) {
            let ncxPath = resolveRelative(ncxItem.href, baseDir: opfDir)
            if let ncxXML = extractString(from: archive, lookup: entryLookup, path: ncxPath),
               let ncxDoc = try? SwiftSoup.parse(ncxXML, "", Parser.xmlParser()),
               let navPoints = try? ncxDoc.select("navPoint").array() {
                let ncxDir = (ncxPath as NSString).deletingLastPathComponent
                for point in navPoints {
                    guard let label = try? point.select("navLabel > text").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines),
                          let src = try? point.select("content[src]").first()?.attr("src"),
                          !label.isEmpty else { continue }
                    let target = resolveRelative(src, baseDir: ncxDir)
                    if let pageIdx = hrefToFirstPage[target] {
                        tocEntries.append(EPUBTOCEntry(title: label, pageIndex: pageIdx))
                    }
                }
            }
        }

        if coverPath == nil, case .image(let firstImg) = pages.first?.content {
            coverPath = firstImg
        }
        let coverPageIndex: Int? = coverPath.flatMap { path in
            let target = normalizePath(path).lowercased()
            return pages.firstIndex {
                if case .image(let p) = $0.content { return normalizePath(p).lowercased() == target }
                return false
            }
        }

        let metadata = EPUBMetadata(
            title: title?.isEmpty == true ? nil : title,
            author: author?.isEmpty == true ? nil : author,
            language: language?.isEmpty == true ? nil : language,
            pageProgressionDirection: direction,
            isFixedLayout: isFixedLayout || pages.allSatisfy {
                if case .image = $0.content { return true }
                return false
            },
            coverImagePath: coverPath
        )

        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: tocEntries,
            coverPageIndex: coverPageIndex,
            fingerprint: fingerprint
        )
    }

    private static func parseImageArchiveFallback(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        allPaths: [String],
        fingerprint: EPUBFileFingerprint?
    ) throws -> EPUBDocument {
        let imagePaths = allPaths
            .filter { isImagePath($0) && !$0.lowercased().contains("__macosx") && !($0 as NSString).lastPathComponent.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        guard !imagePaths.isEmpty else {
            throw EPUBParserError.emptyBook
        }

        let pages = imagePaths.enumerated().map { idx, path in
            EPUBPage(id: idx, content: .image(archivePath: path), sourceHref: path, spreadHint: nil)
        }
        let metadata = EPUBMetadata(
            title: url.deletingPathExtension().lastPathComponent,
            author: nil,
            language: "ja",
            pageProgressionDirection: .rtl,
            isFixedLayout: true,
            coverImagePath: imagePaths.first
        )
        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: [],
            coverPageIndex: 0,
            fingerprint: fingerprint
        )
    }

    private static func extractImageSources(from doc: Document) -> [String] {
        var results: [String] = []
        guard let nodes = try? doc.select("img, image").array() else {
            return []
        }
        for node in nodes {
            if let attrs = node.getAttributes() {
                for attr in attrs {
                    let key = attr.getKey().lowercased()
                    if key == "src" || key == "href" || key.hasSuffix(":href") {
                        let val = attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !val.isEmpty && !val.hasPrefix("data:") {
                            results.append(val)
                            break
                        }
                    }
                }
            }
        }
        return results
    }

    private static func resolveRelative(_ href: String, baseDir: String) -> String {
        let stripped = href.components(separatedBy: "#").first ?? href
        let decoded = stripped.removingPercentEncoding ?? stripped
        if baseDir.isEmpty {
            return normalizePath(decoded)
        }
        return normalizePath("\(baseDir)/\(decoded)")
    }

    private static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    public static func normalizePath(_ path: String) -> String {
        var cleaned = path.replacingOccurrences(of: "\\", with: "/")
        while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
        while cleaned.hasPrefix("/") { cleaned.removeFirst() }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: true)
        var resolved: [Substring] = []
        for part in parts {
            if part == "." { continue }
            if part == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
            } else {
                resolved.append(part)
            }
        }
        return resolved.joined(separator: "/")
    }
}
