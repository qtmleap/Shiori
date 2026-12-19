import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation

/// Physical pixel characteristics of the current device used to size downloaded manga pages
/// cleanly to native display density without wasting pixels.
public struct DeviceDisplayProfile: Sendable, Equatable {
    public let shortEdgePx: Int
    public let longEdgePx: Int
    public let isPad: Bool

    public init(shortEdgePx: Int, longEdgePx: Int, isPad: Bool) {
        let s = max(shortEdgePx, 1)
        let l = max(longEdgePx, s)
        self.shortEdgePx = s
        self.longEdgePx = l
        self.isPad = isPad
    }

    /// Captures the active device's native pixel bounds on the main actor.
    @MainActor
    public static func current() -> DeviceDisplayProfile {
        let nativeSize: CGSize = {
            if let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first {
                return scene.screen.nativeBounds.size
            }
            return UIScreen.main.nativeBounds.size
        }()
        let w = Int(nativeSize.width.rounded())
        let h = Int(nativeSize.height.rounded())
        return DeviceDisplayProfile(
            shortEdgePx: min(w, h),
            longEdgePx: max(w, h),
            isPad: UIDevice.current.userInterfaceIdiom == .pad
        )
    }

    /// Computes the target max pixel dimension for a single portrait page under `quality`.
    public func portraitPageMaxPixel(for quality: DownloadQuality) -> Int {
        switch quality {
        case .original:
            return 0
        case .high:
            if isPad {
                // Fit full-height portrait reading on iPad while capping giant 13" displays sensibly.
                return min(max(longEdgePx, 1920), 2400)
            } else {
                // On iPhone, manga fills screen width (`shortEdgePx`) with ~1:1.45 aspect ratio.
                let widthFittedHeight = Int((Double(shortEdgePx) * 1.45).rounded())
                return min(max(widthFittedHeight, 1440), min(longEdgePx, 2048))
            }
        case .compact:
            let highTarget = portraitPageMaxPixel(for: .high)
            let scaled = Int((Double(highTarget) * 0.80).rounded())
            return min(max(scaled, 1280), 1440)
        case .ultraCompact:
            return 1280
        }
    }

    /// Computes the target max pixel dimension for an image of `width × height`, preserving extra
    /// width for pre-joined two-page landscape spreads so vertical text stays crisp.
    public func targetMaxPixel(
        forImageWidth width: Int,
        height: Int,
        quality: DownloadQuality
    ) -> Int {
        let base = portraitPageMaxPixel(for: quality)
        guard base > 0 else { return 0 }
        let isLandscapeSpread = width > 0 && height > 0 && Double(width) > Double(height) * 1.1
        if isLandscapeSpread {
            return Int((Double(base) * 1.42).rounded())
        }
        return base
    }
}

/// Off-main-thread EPUB image optimizer powered by Apple's `ImageIO` hardware media engine.
///
/// Re-encodes raster page images inside a downloaded EPUB into space-efficient HEIC (with automatic
/// JPEG fallback), sizing each page to match the current device's native display resolution while
/// protecting landscape two-page spreads. Already-compressed image entries are stored uncompressed
/// (`.none`) inside the ZIP container so page turning incurs zero zlib decompression overhead.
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

    /// Re-packs `inputURL` into `outputURL` with images optimized for `quality` and `displayProfile`.
    ///
    /// - Parameters:
    ///   - inputURL: Source EPUB/ZIP file on disk.
    ///   - outputURL: Destination path for the optimized archive (overwritten if present).
    ///   - quality: Target download quality preset. When `.original`, copies the file untouched.
    ///   - displayProfile: Optional target device pixel profile; falls back to `quality.maxPixelDimension`.
    ///   - onProgress: Optional progress callback reporting `0.0...1.0` as archive entries are written.
    public static func compress(
        inputURL: URL,
        outputURL: URL,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile? = nil,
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
                        quality: quality,
                        displayProfile: displayProfile,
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
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile?,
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

        let oriented = orientedPixelDimensions(of: source)
        let desiredMaxPixel: Int
        if let oriented {
            if let displayProfile {
                desiredMaxPixel = displayProfile.targetMaxPixel(
                    forImageWidth: oriented.width,
                    height: oriented.height,
                    quality: quality
                )
            } else {
                let isSpread = Double(oriented.width) > Double(oriented.height) * 1.1
                desiredMaxPixel = isSpread
                    ? Int((Double(quality.maxPixelDimension) * 1.42).rounded())
                    : quality.maxPixelDimension
            }
        } else {
            desiredMaxPixel = displayProfile?.portraitPageMaxPixel(for: quality) ?? quality.maxPixelDimension
        }

        let sourceMaxSide = oriented.map { max($0.width, $0.height) }
        let targetMax = sourceMaxSide.map { min($0, desiredMaxPixel) } ?? desiredMaxPixel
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

    private static func orientedPixelDimensions(of source: CGImageSource) -> (width: Int, height: Int)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // EXIF orientations 5...8 transpose width and height.
        if (5...8).contains(orientation) {
            return (height, width)
        }
        return (width, height)
    }
}
