import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation

/// Off-main-thread EPUB image optimizer powered by Apple's `ImageIO` hardware media engine.
///
/// Re-encodes raster page images inside a downloaded EPUB into space-efficient HEIC (with automatic
/// JPEG fallback) at **100% original pixel resolution** — avoiding non-integer downscaling moiré on
/// manga screentones while automatically keeping higher quality on color pages (covers / color spreads).
/// Already-compressed image entries are stored uncompressed (`.none`) inside the ZIP container so
/// page turning incurs zero zlib decompression overhead.
public enum EPUBCompressor {
    private static let compressibleExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "bmp", "tif", "tiff", "heic",
    ]

    public struct Result: Sendable, Equatable {
        public let originalBytes: Int64
        public let compressedBytes: Int64
        public let processedImageCount: Int
        public let reencodedImageCount: Int
    }

    /// Re-packs `inputURL` into `outputURL` with images optimized for `quality` and `displayProfile`.
    ///
    /// - Parameters:
    ///   - inputURL: Source EPUB/ZIP file on disk.
    ///   - outputURL: Destination path for the optimized archive (overwritten if present).
    ///   - quality: Target download quality preset. When `.original`, copies the file untouched.
    ///   - displayProfile: Optional target device pixel profile; falls back to `quality.maxPixelDimension`.
    ///   - onProgress: Optional progress callback reporting `0.0...1.0` as archive entries are written.
    /// - Throws: `EPUBExtractionLimitError` when an entry, or the whole archive, inflates beyond the parser's limits.
    public static func compress(
        inputURL: URL,
        outputURL: URL,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil,
    ) throws -> Result {
        try compress(
            inputURL: inputURL,
            outputURL: outputURL,
            quality: quality,
            displayProfile: displayProfile,
            limits: ExtractionLimits(),
            onProgress: onProgress,
        )
    }

    /// Replaced by tests to avoid building gigabyte-sized archives.
    struct ExtractionLimits {
        var entryBytes = EPUBParser.maxEntryBytes
        var archiveBytes = EPUBParser.maxArchiveTotalBytes
    }

    static func compress( // swiftlint:disable:this function_parameter_count
        inputURL: URL,
        outputURL: URL,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile?,
        limits: ExtractionLimits,
        onProgress: (@Sendable (Double) -> Void)?,
    ) throws -> Result {
        let fm = FileManager.default
        let originalBytes = Int64((try? inputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        if quality == .original {
            if fm.fileExists(atPath: outputURL.path) {
                try fm.removeItem(at: outputURL)
            }
            try fm.copyItem(at: inputURL, to: outputURL)
            onProgress?(1.0)
            return Result(
                originalBytes: originalBytes,
                compressedBytes: originalBytes,
                processedImageCount: 0,
                reencodedImageCount: 0,
            )
        }

        let sourceArchive = try Archive(url: inputURL, accessMode: .read)
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        let destArchive = try Archive(url: outputURL, accessMode: .create)

        var fileEntries: [Entry] = []
        for entry in sourceArchive where entry.type == .file {
            fileEntries.append(entry)
        }

        // Per EPUB OCF spec, `mimetype` must be the first entry and stored uncompressed.
        fileEntries.sort { lhs, rhs in
            if lhs.path == "mimetype" {
                return true
            }
            if rhs.path == "mimetype" {
                return false
            }
            return false
        }

        let totalCount = max(fileEntries.count, 1)
        let heicQuality = quality.heicCompressionQuality
        let colorHeicQuality = quality.colorPageHEICQuality
        let jpegQuality = quality.jpegCompressionQuality
        let heicAvailable = isHEICEncodingSupported()

        var processedImages = 0
        var reencodedImages = 0
        var remainingBytes = limits.archiveBytes

        for (index, entry) in fileEntries.enumerated() {
            if Task.isCancelled {
                try? fm.removeItem(at: outputURL)
                throw CancellationError()
            }

            try autoreleasepool {
                let rawData = try extract(entry, from: sourceArchive, limits: limits, remainingBytes: &remainingBytes)

                let ext = (entry.path as NSString).pathExtension.lowercased()
                let isImage = compressibleExtensions.contains(ext)
                let outputData: Data

                if isImage {
                    processedImages += 1
                    if let optimized = optimizeImageData(
                        rawData,
                        quality: quality,
                        displayProfile: displayProfile,
                        heicQuality: heicQuality,
                        colorHeicQuality: colorHeicQuality,
                        jpegQuality: jpegQuality,
                        preferHEIC: heicAvailable,
                    ), optimized.count < rawData.count {
                        outputData = optimized
                        reencodedImages += 1
                    } else {
                        outputData = rawData
                    }
                } else {
                    outputData = rawData
                }

                // Store `mimetype` and already-compressed images without deflate for spec compliance
                // and fast random-access page decoding; deflate XML/HTML/CSS metadata entries.
                let method: CompressionMethod = (entry.path == "mimetype" || isImage) ? .none : .deflate
                try destArchive.addEntry(
                    with: entry.path,
                    type: .file,
                    uncompressedSize: Int64(outputData.count),
                    compressionMethod: method,
                    provider: { position, size in
                        let start = Int(position)
                        let end = min(start + size, outputData.count)
                        return outputData.subdata(in: start ..< end)
                    },
                )
            }

            onProgress?(Double(index + 1) / Double(totalCount))
        }

        let compressedBytes = Int64((try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return Result(
            originalBytes: originalBytes,
            compressedBytes: compressedBytes,
            processedImageCount: processedImages,
            reencodedImageCount: reencodedImages,
        )
    }

    private static func extract(
        _ entry: Entry,
        from archive: Archive,
        limits: ExtractionLimits,
        remainingBytes: inout Int,
    ) throws -> Data {
        do {
            let data = try archive.extractBounded(entry, maxBytes: min(limits.entryBytes, remainingBytes))
            remainingBytes -= data.count
            return data
        } catch EPUBExtractionLimitError.entryTooLarge where remainingBytes < limits.entryBytes {
            throw EPUBExtractionLimitError.archiveTooLarge
        }
    }

    private static func isHEICEncodingSupported() -> Bool {
        guard let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] else {
            return false
        }
        return supported.contains(UTType.heic.identifier)
    }
}
