import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

extension EPUBCompressor {
    /// Re-encodes raster image bytes using `ImageIO`:
    /// - `.high`: preserves 100% original pixel resolution (zero downscaling / zero moiré).
    /// - `.compact` / `.ultraCompact`: fits to 100% native device display width (never upscaling,
    ///   with 1.42× width protection for landscape two-page spreads).
    /// Automatically keeps higher quality on color pages (covers / opening color spreads).
    static func optimizeImageData( // swiftlint:disable:this cyclomatic_complexity function_parameter_count
        _ data: Data,
        quality: DownloadQuality,
        displayProfile: DeviceDisplayProfile?,
        heicQuality: Double,
        colorHeicQuality: Double,
        jpegQuality: Double,
        preferHEIC: Bool,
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
                    quality: quality,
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
                kCGImageSourceThumbnailMaxPixelSize: targetMax,
            ]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            cgImage = scaled
        } else if orientation == 1,
                  let direct = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        {
            cgImage = direct
        } else if let maxSide = sourceMaxSide {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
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
        let width = cg.width
        let height = cg.height
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
        ) else {
            return nil
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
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
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
        ) else {
            return true
        }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var coloredPixels = 0
        for i in stride(from: 0, to: buf.count, by: 4) {
            let red = Int(buf[i])
            let green = Int(buf[i + 1])
            let blue = Int(buf[i + 2])
            if max(abs(red - green), abs(green - blue), abs(red - blue)) > 18 {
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
            nil,
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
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
              width > 0, height > 0
        else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // EXIF orientations 5...8 transpose width and height.
        if (5 ... 8).contains(orientation) {
            return (height, width)
        }
        return (width, height)
    }
}
