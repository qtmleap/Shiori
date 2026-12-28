import Foundation
import os
import ZIPFoundation

/// EPUB 2/3 & image-archive parser powered by `ZIPFoundation` (MIT) and `SwiftSoup` (MIT). Also opens PDF files.
public enum EPUBParser {
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic"]
    private static let documentCache: NSCache<NSString, EPUBDocument> = {
        let cache = NSCache<NSString, EPUBDocument>()
        cache.countLimit = 4
        return cache
    }()

    /// Identifies what a parse started from; evictions make it obsolete.
    private struct CacheGeneration: Equatable {
        var epoch: UInt64
        var url: UInt64
    }

    private struct CacheEvictions {
        /// Advanced by `clearDocumentCache()`.
        var epoch: UInt64 = 0
        /// Evictions per cache key since `epoch` last advanced.
        var byKey: [String: UInt64] = [:]

        func generation(of key: String) -> CacheGeneration {
            CacheGeneration(epoch: epoch, url: byKey[key, default: 0])
        }
    }

    /// Held while evicting and while publishing, so a document is never published after its eviction.
    private static let cacheEvictions = OSAllocatedUnfairLock(initialState: CacheEvictions())

    /// Evicts any cached open `EPUBDocument` for `url` (call after replacing an EPUB file in place).
    /// An `openCached(url:)` that is still parsing the old file will not put its document back into the cache.
    public static func evictCachedDocument(for url: URL) {
        let key = url.standardizedFileURL.path
        cacheEvictions.withLock { evictions in
            evictions.byKey[key, default: 0] += 1
            documentCache.removeObject(forKey: key as NSString)
        }
    }

    /// Opens an EPUB with an in-memory cache (up to 4 recently read books) so reopening skips ZIP/XHTML re-parsing.
    public static func openCached(url: URL) throws -> EPUBDocument {
        try openCached(url: url) { try open(url: $0) }
    }

    /// - Parameter parse: Opens the file on a cache miss (replaced by tests to interleave an eviction).
    static func openCached(url: URL, parse: (URL) throws -> EPUBDocument) throws -> EPUBDocument {
        let key = url.standardizedFileURL.path
        if let cached = documentCache.object(forKey: key as NSString) {
            return cached
        }
        let generation = cacheEvictions.withLock { $0.generation(of: key) }
        let doc = try parse(url)
        cacheEvictions.withLock { evictions in
            guard evictions.generation(of: key) == generation else { return }
            documentCache.setObject(doc, forKey: key as NSString)
        }
        return doc
    }

    public static func clearDocumentCache() {
        cacheEvictions.withLock { evictions in
            evictions.epoch += 1
            evictions.byKey.removeAll()
            documentCache.removeAllObjects()
        }
    }

    /// - Parameter persistMeta: Pass `false` for temporary files (download validation) so the persistent structure
    ///   cache under `Caches/ShioriEPUBMeta/` is neither read nor written.
    public static func open(url: URL, persistMeta: Bool = true) throws -> EPUBDocument {
        try open(url: url, persistMeta: persistMeta, didOpenArchive: {})
    }

    /// - Parameter didOpenArchive: Runs between opening and parsing (used by tests to replace the file meanwhile).
    static func open(url: URL, persistMeta: Bool, didOpenArchive: () throws -> Void) throws -> EPUBDocument {
        if PDFDocumentReader.isPDF(at: url) {
            return try openPDF(url: url)
        }

        // Taken before the file is opened and compared again afterwards: unless both agree, it is unknown which
        // version of the file `archive` reads, and the structure cache must not be used.
        // A `nil` fingerprint also turns every later `persistMeta()` on the returned document into a no-op.
        let fingerprint = persistMeta ? EPUBFileFingerprint(url: url) : nil
        func isUnchanged() -> Bool {
            fingerprint != nil && fingerprint == EPUBFileFingerprint(url: url)
        }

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

        try didOpenArchive()

        // Persistent structure cache: skip every XHTML / OPF / nav parse on repeat opens.
        if let fingerprint, let record = EPUBMetaStore.load(fingerprint: fingerprint), isUnchanged(),
           let restored = EPUBDocument.restore(
               record: record,
               url: url,
               archive: archive,
               entryLookup: entryLookup,
               fingerprint: fingerprint,
           )
        {
            return restored
        }

        let document: EPUBDocument = if entryLookup["META-INF/container.xml"] != nil || entryLookup["meta-inf/container.xml"] !=
            nil
        {
            try parseEPUB(url: url, archive: archive, entryLookup: entryLookup, allPaths: allPaths, fingerprint: fingerprint)
        } else {
            try parseImageArchiveFallback(
                url: url,
                archive: archive,
                entryLookup: entryLookup,
                allPaths: allPaths,
                fingerprint: fingerprint,
            )
        }
        if isUnchanged() {
            document.persistMeta()
        } else {
            document.discardFingerprint()
        }
        return document
    }

    /// Returns `nil` when the entry is missing, unreadable, or inflates to more than `maxBytes`.
    static func extractString(
        from archive: Archive,
        lookup: [String: Entry],
        path: String,
        maxBytes: Int = maxEntryBytes,
    ) -> String? {
        let norm = normalizePath(path)
        guard let entry = lookup[norm] ?? lookup[norm.lowercased()],
              let data = try? archive.extractBounded(entry, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    static func resolveRelative(_ href: String, baseDir: String) -> String {
        let stripped = href.components(separatedBy: "#").first ?? href
        let decoded = stripped.removingPercentEncoding ?? stripped
        if baseDir.isEmpty {
            return normalizePath(decoded)
        }
        return normalizePath("\(baseDir)/\(decoded)")
    }

    static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    public static func normalizePath(_ path: String) -> String {
        var cleaned = path.replacingOccurrences(of: "\\", with: "/")
        while cleaned.hasPrefix("./") {
            cleaned.removeFirst(2)
        }
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: true)
        var resolved: [Substring] = []
        for part in parts {
            if part == "." {
                continue
            }
            if part == ".." {
                if !resolved.isEmpty {
                    resolved.removeLast()
                }
            } else {
                resolved.append(part)
            }
        }
        return resolved.joined(separator: "/")
    }
}
