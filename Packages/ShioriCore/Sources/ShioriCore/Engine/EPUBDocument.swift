import Foundation
import ImageIO
import os
import UIKit
import ZIPFoundation

// MARK: - Document

/// Loaded EPUB (or CBZ/ZIP fallback) document backed by MIT-licensed `ZIPFoundation` and `SwiftSoup`, or a PDF read
/// through `PDFKit` whose pages are all image pages.
///
/// Thread-safety model: all stored properties are immutable once `EPUBParser` returns, except the lock-protected
/// caches (`NSCache`, `wideState`, `aspectState`, `prefetchGeneration`, `loaderBox`). File handles
/// are only touched through `DocumentHandlePool`, which hands each one to exactly one caller at a time.
public final class EPUBDocument: @unchecked Sendable {
    public let url: URL
    public let metadata: EPUBMetadata
    public let pages: [EPUBPage]
    public let toc: [EPUBTOCEntry]
    /// Index of the page whose image is the book cover (when the cover is part of the spine).
    public let coverPageIndex: Int?
    private let sortedTOC: [EPUBTOCEntry]

    private let source: PageSource
    /// Key of the persistent structure cache; `nil` = never persisted.
    private(set) var fingerprint: EPUBFileFingerprint?

    private let imageCache = NSCache<NSNumber, CachedImage>()
    private let hiResCache = NSCache<NSNumber, CachedImage>()
    private let thumbnailCache = NSCache<NSNumber, CachedImage>()

    let wideState = OSAllocatedUnfairLock(initialState: WideState())
    let aspectState = OSAllocatedUnfairLock(initialState: [Int: CGFloat]())
    private let prefetchGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let loaderBox = OSAllocatedUnfairLock<PageImageLoader?>(initialState: nil)

    /// Pages wider than `height * threshold` are treated as single-page spreads (見開き).
    public static let wideAspectThreshold: CGFloat = 1.15

    private static let extractBufferSize = 262_144
    static let headerReadSteps = [65_536, 524_288]
    private static let defaultMaxPixelStore = OSAllocatedUnfairLock<CGFloat>(initialState: 2600)

    /// Default longest-side pixel limit for page bitmaps. `PageCurlContainer` sets this from the screen's native
    /// resolution when the reader appears; use `loadPageImage(at:maxPixelDimension:)` with a larger value for zoom.
    public static var defaultPageMaxPixelDimension: CGFloat {
        get { defaultMaxPixelStore.withLock { $0 } }
        set { defaultMaxPixelStore.withLock { $0 = min(max(newValue, 1200), 4096) } }
    }

    convenience init(
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        metadata: EPUBMetadata,
        pages: [EPUBPage],
        toc: [EPUBTOCEntry],
        coverPageIndex: Int? = nil,
        fingerprint: EPUBFileFingerprint? = nil,
        wideIndices: Set<Int>? = nil,
        aspectRatios: [Int: CGFloat] = [:],
    ) {
        self.init(
            url: url,
            source: .archive(.init(url: url, primary: archive, fingerprint: fingerprint), entries: entryLookup),
            metadata: metadata,
            pages: pages,
            toc: toc,
            coverPageIndex: coverPageIndex,
            fingerprint: fingerprint,
            wideIndices: wideIndices,
            aspectRatios: aspectRatios,
        )
    }

    init(
        url: URL,
        source: PageSource,
        metadata: EPUBMetadata,
        pages: [EPUBPage],
        toc: [EPUBTOCEntry],
        coverPageIndex: Int? = nil,
        fingerprint: EPUBFileFingerprint? = nil,
        wideIndices: Set<Int>? = nil,
        aspectRatios: [Int: CGFloat] = [:],
    ) {
        self.url = url
        self.source = source
        self.metadata = metadata
        self.pages = pages
        self.toc = toc
        self.coverPageIndex = coverPageIndex
        self.fingerprint = fingerprint
        sortedTOC = toc.sorted(by: { $0.pageIndex < $1.pageIndex })
        wideState.withLock {
            if let wideIndices {
                $0.indices = wideIndices
                $0.isComplete = true
            }
        }
        aspectState.withLock { $0 = aspectRatios }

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

    /// The file changed while it was being parsed. Only for `EPUBParser.open`, before the document is shared.
    func discardFingerprint() {
        fingerprint = nil
    }

    public var pageCount: Int { pages.count }

    /// `true` when *any* page is an image. Use `isImageOnly` to decide whether chapter progress applies.
    public var isImageBasedManga: Bool {
        pages.contains {
            if case .image = $0.content { return true }
            return false
        }
    }

    /// `true` when at least one page is reflowable text (also for books that mix text chapters with image pages).
    public var hasTextPages: Bool {
        pages.contains {
            if case .text = $0.content { return true }
            return false
        }
    }

    /// `true` when no page has a position within itself, i.e. `chapterProgress` is meaningless for the whole book.
    /// Unlike `isImageBasedManga`, an illustrated novel (image cover + text chapters) is *not* image-only.
    public var isImageOnly: Bool { !hasTextPages }

    private var loader: PageImageLoader {
        loaderBox.withLock { box in
            if let box { return box }
            let created = PageImageLoader(document: self)
            box = created
            return created
        }
    }

    // MARK: Extraction

    /// `nil` when there is no such entry, or no archive at all.
    private func withEntry<T>(
        at archivePath: String,
        isForeground: Bool,
        _ body: (Archive, Entry) -> T?,
    ) -> T? {
        guard case let .archive(pool, entries) = source else { return nil }
        let normalized = EPUBParser.normalizePath(archivePath)
        guard let entry = entries[normalized] ?? entries[normalized.lowercased()] else { return nil }
        return pool.withHandle(isForeground: isForeground) { body($0, entry) }
    }

    /// `nil` when the entry is missing, unreadable or inflates beyond `EPUBParser.maxEntryBytes`.
    func extractData(at archivePath: String, isForeground: Bool) -> Data? {
        withEntry(at: archivePath, isForeground: isForeground) { archive, entry in
            try? archive.extractBounded(entry, bufferSize: Self.extractBufferSize, skipCRC32: true)
        }
    }

    /// Reads only the first `limit` bytes of an entry (enough for image headers) and aborts extraction early.
    func extractPrefix(at archivePath: String, limit: Int, isForeground: Bool) -> (data: Data, isComplete: Bool)? {
        withEntry(at: archivePath, isForeground: isForeground) { archive, entry in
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
           let decoded = Self.decodeImage(from: data, maxPixelDimension: Self.defaultPageMaxPixelDimension)
        {
            return decoded.image
        }
        return pageImage(at: 0)
    }

    // MARK: Page images

    private func cache(for tier: LoadKey.Tier) -> NSCache<NSNumber, CachedImage> {
        switch tier {
            case .page: imageCache
            case .hiRes: hiResCache
            case .thumbnail: thumbnailCache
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
        isForeground: Bool = true,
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
        if index + 1 <= upper { ordered.append(contentsOf: (index + 1) ... upper) }
        ordered.append(contentsOf: (lower ... min(index, upper)).reversed())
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
        let loader = loader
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
    func decodeBlocking(key: LoadKey, isForeground: Bool) -> UIImage? {
        if Task.isCancelled { return nil }
        guard pages.indices.contains(key.index),
              case let .image(archivePath) = pages[key.index].content else { return nil }
        if let hit = cachedImage(for: key) { return hit }
        let maxPixel = CGFloat(key.maxPixel)
        let image: UIImage
        if case let .pdf(reader) = source {
            guard let page = reader.renderPage(at: key.index, maxPixelDimension: maxPixel, isForeground: isForeground)
            else { return nil }
            image = page
        } else {
            guard let data = extractData(at: archivePath, isForeground: isForeground),
                  !Task.isCancelled,
                  let decoded = Self.decodeImage(from: data, maxPixelDimension: maxPixel) else { return nil }
            if let size = decoded.sourceSize { noteSourceSize(size, at: key.index) }
            image = decoded.image
        }
        if Task.isCancelled { return nil }

        let cost = (image.cgImage?.width ?? Int(image.size.width)) * (image.cgImage?.height ?? Int(image.size.height)) * 4
        cache(for: key.tier).setObject(
            CachedImage(image: image, requestedMaxPixel: key.maxPixel),
            forKey: NSNumber(value: key.index),
            cost: cost,
        )
        return image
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
}
