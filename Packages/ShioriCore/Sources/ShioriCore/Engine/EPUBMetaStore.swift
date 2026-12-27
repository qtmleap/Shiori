import Foundation

// MARK: - Persistent structure cache

/// Identifies one version of a book file. The inode tells a file from its replacement at the same path even when size
/// and modification date agree.
struct EPUBFileFingerprint: Equatable, Sendable {
    let name: String
    let fileNumber: UInt64
    let size: Int64
    let modifiedAt: Double

    init?(url: URL) {
        // `FileManager`, not `URL.resourceValues`, whose per-instance cache could return the old values.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
        name = url.lastPathComponent
        self.fileNumber = fileNumber
        self.size = size
        modifiedAt = (attributes[.modificationDate] as? Date ?? .distantPast).timeIntervalSince1970
    }

    var cacheFileName: String {
        let key = "\(name)|\(fileNumber)|\(size)|\(Int64(modifiedAt * 1000))"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16) + ".json"
    }
}

struct EPUBMetaRecord: Codable {
    /// Bump whenever page extraction changes so stale cached page lists are re-parsed.
    /// v2: reflowable XHTML keeps prose + illustrations in reading order (previously images discarded the text).
    /// v3: CRLF inside a paragraph collapses like any other source line break; prefixed package documents are read.
    /// v4: records are bound to the file's inode.
    /// v5: ruby readings are kept as annotations.
    /// v6: image archives no longer claim to be read right to left.
    /// v7: image archives take title, author, series and volume from `ComicInfo.xml`.
    static let currentVersion = 7

    struct PageRecord: Codable {
        var imagePath: String?
        var textTitle: String?
        var textBody: String?
        var rubyAnnotations: [EPUBRubyAnnotation]?
        var isText: Bool
        var href: String?
        var hint: String?
    }

    struct TOCRecord: Codable {
        var title: String
        var pageIndex: Int
    }

    var version: Int
    var fileNumber: UInt64
    var fileSize: Int64
    var modifiedAt: Double
    var title: String?
    var author: String?
    var series: String?
    var volumeNumber: Double?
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

enum EPUBMetaStore {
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
              record.fileNumber == fingerprint.fileNumber,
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
            options: [.skipsHiddenFiles],
        ), files.count > maxEntries else { return }
        let sorted = files.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhs < rhs
        }
        for file in sorted.prefix(files.count - maxEntries + 100) {
            try? fm.removeItem(at: file)
        }
    }

    static func removeAll() throws {
        guard let dir = directory, FileManager.default.fileExists(atPath: dir.path) else { return }
        try FileManager.default.removeItem(at: dir)
    }
}
