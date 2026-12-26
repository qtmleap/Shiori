import Foundation
import ZIPFoundation

/// A ZIP entry inflated to more than the reader accepts. Declared ZIP sizes are attacker-controlled, so the limits are
/// enforced on the bytes that actually come out.
public enum EPUBExtractionLimitError: LocalizedError, Equatable, Sendable {
    case entryTooLarge
    case archiveTooLarge

    public var errorDescription: String? {
        ShioriL10n.text("書籍ファイルの展開サイズが上限を超えています。")
    }
}

extension EPUBParser {
    /// Upper bound for one inflated archive entry (64 MiB).
    public static let maxEntryBytes = 64 << 20
    /// Upper bound for everything inflated while re-packing one archive (2 GiB).
    public static let maxArchiveTotalBytes = 2 << 30
}

extension Archive {
    /// Inflates `entry` into memory, throwing `EPUBExtractionLimitError.entryTooLarge` before exceeding `maxBytes`.
    func extractBounded(
        _ entry: Entry,
        maxBytes: Int = EPUBParser.maxEntryBytes,
        bufferSize: Int = 262_144,
        skipCRC32: Bool = false,
    ) throws -> Data {
        var output = Data()
        output.reserveCapacity(Swift.min(Int(clamping: entry.uncompressedSize), maxBytes))
        _ = try extract(entry, bufferSize: bufferSize, skipCRC32: skipCRC32) { chunk in
            guard chunk.count <= maxBytes - output.count else { throw EPUBExtractionLimitError.entryTooLarge }
            output.append(chunk)
        }
        return output
    }
}
