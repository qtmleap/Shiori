import Foundation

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

struct EPUBMetaRecord: Codable {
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
