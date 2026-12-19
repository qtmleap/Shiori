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
    /// Returns `0` when original pixel dimensions should be preserved untouched (`.original`, `.high`).
    public func portraitPageMaxPixel(for quality: DownloadQuality) -> Int {
        switch quality {
        case .original, .high:
            return 0
        case .standard, .compact, .ultraCompact:
            if isPad {
                // Fit full-height portrait reading on iPad while capping giant 13" displays sensibly.
                return min(max(longEdgePx, 1920), 2400)
            } else {
                // On iPhone, manga fills screen width (`shortEdgePx`) with ~1:1.45 aspect ratio (100% native width).
                let widthFittedHeight = Int((Double(shortEdgePx) * 1.45).rounded())
                return min(max(widthFittedHeight, 1440), min(longEdgePx, 2048))
            }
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
/// JPEG fallback) at **100% original pixel resolution** — avoiding non-integer downscaling moiré on
/// manga screentones while automatically keeping higher quality on color pages (covers / color spreads).
/// Already-compressed image entries are stored uncompressed (`.none`) inside the ZIP container so
/// page turning incurs zero zlib decompression overhead.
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
        let colorHeicQuality = quality.colorPageHEICQuality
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
                        colorHeicQuality: colorHeicQuality,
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

    /// Re-encodes raster image bytes using `ImageIO`:
    /// - `.high`: preserves 100% original pixel resolution (zero downscaling / zero moiré).
    /// - `.compact` / `.ultraCompact`: fits to 100% native device display width (never upscaling,
    ///   with 1.42× width protection for landscape two-page spreads).
    /// Automatically keeps higher quality on color pages (covers / opening color spreads).
    static func optimizeImageData(
        _ data: Data,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile?,
        heicQuality: Double,
        colorHeicQuality: Double,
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

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let colorModel = props?[kCGImagePropertyColorModel] as? String
        let isDeclaredGray = (colorModel == (kCGImagePropertyColorModelGray as String))
        let oriented = orientedPixelDimensions(from: props)

        // Determine target pixel cap: 0 means keep original resolution untouched (`.high`).
        let desiredMaxPixel: Int
        if quality == .high {
            desiredMaxPixel = 0
        } else if let oriented {
            if let displayProfile {
                desiredMaxPixel = displayProfile.targetMaxPixel(
                    forImageWidth: oriented.width,
                    height: oriented.height,
                    quality: quality
                )
            } else {
                let isSpread = Double(oriented.width) > Double(oriented.height) * 1.1
                let fallback = quality.maxPixelDimension
                desiredMaxPixel = isSpread ? Int((Double(fallback) * 1.42).rounded()) : fallback
            }
        } else {
            desiredMaxPixel = displayProfile?.portraitPageMaxPixel(for: quality) ?? quality.maxPixelDimension
        }

        let sourceMaxSide = oriented.map { max($0.width, $0.height) }
        let needsDownscale = desiredMaxPixel > 0 && (sourceMaxSide.map { $0 > desiredMaxPixel } ?? true)
        let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

        let cgImage: CGImage
        if needsDownscale {
            let targetMax = sourceMaxSide.map { min($0, desiredMaxPixel) } ?? desiredMaxPixel
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: targetMax
            ]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            cgImage = scaled
        } else if orientation == 1,
                  let direct = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) {
            cgImage = direct
        } else if let maxSide = sourceMaxSide {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide
            ]
            guard let rotated = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            cgImage = rotated
        } else if let direct = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) {
            cgImage = direct
        } else {
            return nil
        }

        // Apple's HEIC hardware encoder requires RGB/sRGB input (8-bit DeviceGray fails finalize).
        let encodableImage: CGImage
        let isColorPage: Bool
        if isDeclaredGray || cgImage.colorSpace?.model == .monochrome {
            isColorPage = false
            encodableImage = convertToRGBIfNeeded(cgImage) ?? cgImage
        } else {
            isColorPage = detectColorContent(in: cgImage)
            encodableImage = cgImage
        }

        let effectiveHeicQ = isColorPage ? colorHeicQuality : heicQuality
        let effectiveJpegQ = isColorPage ? max(jpegQuality, 0.85) : jpegQuality

        if preferHEIC, let heic = encode(cgImage: encodableImage, type: UTType.heic, quality: effectiveHeicQ) {
            return heic
        }
        return encode(cgImage: encodableImage, type: UTType.jpeg, quality: effectiveJpegQ)
    }

    private static func convertToRGBIfNeeded(_ cg: CGImage) -> CGImage? {
        guard cg.colorSpace?.model == .monochrome else { return cg }
        let w = cg.width
        let h = cg.height
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Fast 32×32 chromaticity probe (~0.1ms) to distinguish color covers/spreads from monochrome manga pages.
    private static func detectColorContent(in cg: CGImage) -> Bool {
        let side = 32
        var buf = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(
            data: &buf,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return true
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var coloredPixels = 0
        for i in stride(from: 0, to: buf.count, by: 4) {
            let r = Int(buf[i])
            let g = Int(buf[i + 1])
            let b = Int(buf[i + 2])
            if max(abs(r - g), abs(g - b), abs(r - b)) > 18 {
                coloredPixels += 1
            }
        }
        return coloredPixels >= 12 // > ~1.1% saturated pixels => color page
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

    private static func orientedPixelDimensions(from props: [CFString: Any]?) -> (width: Int, height: Int)? {
        guard let props,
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
