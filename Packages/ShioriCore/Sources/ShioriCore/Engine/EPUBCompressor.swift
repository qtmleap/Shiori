import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Off-main-thread EPUB image optimizer powered by Apple's `ImageIO` hardware media engine.
///
/// Re-encodes raster page images inside a downloaded EPUB into space-efficient HEIC (with automatic
/// JPEG fallback) while storing already-compressed image entries uncompressed (`.none`) inside the
/// ZIP container so page turning incurs zero zlib decompression overhead.
public enum EPUBCompressor {
    private static let compressibleExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "bmp", "tif", "tiff", "heic"
    ]

    public struct Result: Sendable, Equatable {
        public let originalBytes: Int64
        public let compressedBytes: Int64
        public let processedImageCount: Int
        public let reencodedImageCount: Int
    }

    /// Re-packs `inputURL` into `outputURL` with images optimized for `quality`.
    ///
    /// - Parameters:
    ///   - inputURL: Source EPUB/ZIP file on disk.
    ///   - outputURL: Destination path for the optimized archive (overwritten if present).
    ///   - quality: Target download quality preset. When `.original`, copies the file untouched.
    ///   - onProgress: Optional progress callback reporting `0.0...1.0` as archive entries are written.
    public static func compress(
        inputURL: URL,
        outputURL: URL,
        quality: DownloadQuality,
        onProgress: (@Sendable (Double) -> Void)? = nil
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
                reencodedImageCount: 0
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
            if lhs.path == "mimetype" { return true }
            if rhs.path == "mimetype" { return false }
            return false
        }

        let totalCount = max(fileEntries.count, 1)
        let targetMaxPixel = quality.maxPixelDimension
        let heicQuality = quality.heicCompressionQuality
        let jpegQuality = quality.jpegCompressionQuality
        let heicAvailable = isHEICEncodingSupported()

        var processedImages = 0
        var reencodedImages = 0

        for (index, entry) in fileEntries.enumerated() {
            if Task.isCancelled {
                try? fm.removeItem(at: outputURL)
                throw CancellationError()
            }

            try autoreleasepool {
                var rawData = Data()
                rawData.reserveCapacity(Int(min(entry.uncompressedSize, 16 * 1024 * 1024)))
                _ = try sourceArchive.extract(entry) { chunk in
                    rawData.append(chunk)
                }

                let ext = (entry.path as NSString).pathExtension.lowercased()
                let isImage = compressibleExtensions.contains(ext)
                let outputData: Data

                if isImage {
                    processedImages += 1
                    if let optimized = optimizeImageData(
                        rawData,
                        maxPixelDimension: targetMaxPixel,
                        heicQuality: heicQuality,
                        jpegQuality: jpegQuality,
                        preferHEIC: heicAvailable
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
                        return outputData.subdata(in: start..<end)
                    }
                )
            }

            onProgress?(Double(index + 1) / Double(totalCount))
        }

        let compressedBytes = Int64((try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return Result(
            originalBytes: originalBytes,
            compressedBytes: compressedBytes,
            processedImageCount: processedImages,
            reencodedImageCount: reencodedImages
        )
    }

    private static func isHEICEncodingSupported() -> Bool {
        guard let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] else {
            return false
        }
        return supported.contains(UTType.heic.identifier)
    }

    /// Downsamples (never upscales) and re-encodes raster image bytes using `ImageIO`.
    static func optimizeImageData(
        _ data: Data,
        maxPixelDimension: Int,
        heicQuality: Double,
        jpegQuality: Double,
        preferHEIC: Bool
    ) -> Data? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        // Keep animated images untouched.
        if CGImageSourceGetCount(source) > 1 {
            return nil
        }

        let sourceMaxSide = orientedMaxPixelDimension(of: source)
        let targetMax = sourceMaxSide.map { min($0, maxPixelDimension) } ?? maxPixelDimension
        guard targetMax > 0 else { return nil }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMax
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }

        if preferHEIC, let heic = encode(cgImage: cgImage, type: UTType.heic, quality: heicQuality) {
            return heic
        }
        return encode(cgImage: cgImage, type: UTType.jpeg, quality: jpegQuality)
    }

    private static func encode(cgImage: CGImage, type: UTType, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    private static func orientedMaxPixelDimension(of source: CGImageSource) -> Int? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        return max(width, height)
    }
}
