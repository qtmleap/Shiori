import Foundation
import ZIPFoundation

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
                fingerprint: fingerprint,
            )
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
        document.persistMeta()
        return document
    }

    static func extractString(from archive: Archive, lookup: [String: Entry], path: String) -> String? {
        let norm = normalizePath(path)
        guard let entry = lookup[norm] ?? lookup[norm.lowercased()] else { return nil }
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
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
