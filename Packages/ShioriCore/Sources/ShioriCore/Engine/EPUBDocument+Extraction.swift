import Foundation
import UIKit
import ZIPFoundation

// MARK: - Extraction & Cover

extension EPUBDocument {
    private static let extractBufferSize = 262_144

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
                    if output.count >= limit {
                        throw PrefixReadComplete()
                    }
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
}
