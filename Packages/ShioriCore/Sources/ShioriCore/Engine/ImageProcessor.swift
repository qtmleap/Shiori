import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// On-device margin auto-cropping (余白トリミング) and live CoreImage color/tone adjustments.
public final class ImageProcessor {
    public static let shared = ImageProcessor()

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let cropRectCache = NSCache<NSString, NSValue>()

    private init() {
        cropRectCache.countLimit = 400
    }

    public func clearCache() {
        cropRectCache.removeAllObjects()
        Self.contentRectLock.lock()
        Self.contentRectByImage.removeAllObjects()
        Self.contentRectLock.unlock()
    }

    // MARK: - Zero-copy crop rect

    private static let identityRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let contentRectLock = NSLock()
    /// Weakly keyed by the decoded `CGImage` so a page's rect is computed once per bitmap and released with it.
    private static let contentRectByImage = NSMapTable<AnyObject, NSValue>(
        keyOptions: .weakMemory,
        valueOptions: .strongMemory,
    )

    /// Normalized (0...1, top-left origin) rectangle of the page content with blank margins removed. The value is
    /// ready to assign to `CALayer.contentsRect`, so cropping costs no bitmap copy. Returns the full rect
    /// `(0, 0, 1, 1)` when no meaningful margin is found. Result is cached per bitmap (and per `cacheKey` when
    /// given), so it is cheap to call repeatedly.
    public static func detectNormalizedContentRect(in image: UIImage) -> CGRect {
        guard let cgImage = image.cgImage else { return identityRect }
        contentRectLock.lock()
        let cached = contentRectByImage.object(forKey: cgImage)
        contentRectLock.unlock()
        if let cached {
            return cached.cgRectValue
        }

        let rect = shared.normalizedMarginCropRect(for: image)
        contentRectLock.lock()
        contentRectByImage.setObject(NSValue(cgRect: rect), forKey: cgImage)
        contentRectLock.unlock()
        return rect
    }

    /// Same as `detectNormalizedContentRect(in:)` but memoised by a stable page key (e.g. `"book-12"`), surviving
    /// re-decodes of the same page at a different resolution.
    public static func detectNormalizedContentRect(in image: UIImage, cacheKey: String) -> CGRect {
        shared.normalizedMarginCropRect(for: image, cacheKey: cacheKey)
    }

    /// Cached rect for a stable page key if `detectNormalizedContentRect(in:cacheKey:)` already ran (no pixel work).
    public static func cachedNormalizedContentRect(forKey key: String) -> CGRect? {
        shared.cropRectCache.object(forKey: key as NSString)?.cgRectValue
    }

    /// Cached rect for `image` if it has already been computed (no pixel work).
    public static func cachedNormalizedContentRect(for image: UIImage) -> CGRect? {
        guard let cgImage = image.cgImage else { return nil }
        contentRectLock.lock()
        defer { contentRectLock.unlock() }
        return contentRectByImage.object(forKey: cgImage)?.cgRectValue
    }

    public func normalizedMarginCropRect(for image: UIImage, cacheKey: String? = nil) -> CGRect {
        if let cacheKey, let cached = cropRectCache.object(forKey: cacheKey as NSString) {
            return cached.cgRectValue
        }

        guard let cgImage = image.cgImage else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }

        let sampleWidth = min(cgImage.width, 160)
        let sampleHeight = min(cgImage.height, 220)
        guard sampleWidth >= 16, sampleHeight >= 16 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }

        var pixels = [UInt8](repeating: 255, count: sampleWidth * sampleHeight)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleWidth,
            height: sampleHeight,
            bitsPerComponent: 8,
            bytesPerRow: sampleWidth,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue,
        ) else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))

        let cornerSamples = [
            pixels[0],
            pixels[sampleWidth - 1],
            pixels[(sampleHeight - 1) * sampleWidth],
            pixels[sampleHeight * sampleWidth - 1],
        ]
        let avgCorner = cornerSamples.reduce(0) { $0 + Int($1) } / cornerSamples.count
        let isLightBorder = avgCorner > 127
        let threshold: Int = isLightBorder ? 236 : 22

        func isContentPixel(_ value: UInt8) -> Bool {
            isLightBorder ? Int(value) < threshold : Int(value) > threshold
        }

        func rowHasContent(_ y: Int) -> Bool {
            let offset = y * sampleWidth
            var contentCount = 0
            let minPixels = max(2, sampleWidth / 60)
            for x in 0 ..< sampleWidth where isContentPixel(pixels[offset + x]) {
                contentCount += 1
                if contentCount >= minPixels {
                    return true
                }
            }
            return false
        }

        func colHasContent(_ x: Int, top: Int, bottom: Int) -> Bool {
            var contentCount = 0
            let span = max(1, bottom - top + 1)
            let minPixels = max(2, span / 60)
            for y in top ... bottom where isContentPixel(pixels[y * sampleWidth + x]) {
                contentCount += 1
                if contentCount >= minPixels {
                    return true
                }
            }
            return false
        }

        var top = 0
        while top < sampleHeight / 3 && !rowHasContent(top) {
            top += 1
        }

        var bottom = sampleHeight - 1
        while bottom > sampleHeight * 2 / 3 && !rowHasContent(bottom) {
            bottom -= 1
        }

        var left = 0
        while left < sampleWidth / 3 && !colHasContent(left, top: top, bottom: bottom) {
            left += 1
        }

        var right = sampleWidth - 1
        while right > sampleWidth * 2 / 3 && !colHasContent(right, top: top, bottom: bottom) {
            right -= 1
        }

        let padX = max(2, Int(Double(sampleWidth) * 0.024))
        let padY = max(2, Int(Double(sampleHeight) * 0.024))
        top = max(0, top - padY)
        bottom = min(sampleHeight - 1, bottom + padY)
        left = max(0, left - padX)
        right = min(sampleWidth - 1, right + padX)

        let normX = CGFloat(left) / CGFloat(sampleWidth)
        let normY = CGFloat(top) / CGFloat(sampleHeight)
        let normW = CGFloat(max(1, right - left + 1)) / CGFloat(sampleWidth)
        let normH = CGFloat(max(1, bottom - top + 1)) / CGFloat(sampleHeight)

        let result = if normW < 0.45 || normH < 0.45 {
            CGRect(x: 0, y: 0, width: 1, height: 1)
        } else {
            CGRect(x: normX, y: normY, width: normW, height: normH)
        }

        if let cacheKey {
            cropRectCache.setObject(NSValue(cgRect: result), forKey: cacheKey as NSString)
        }
        return result
    }

    public func cropMargins(of image: UIImage, cacheKey: String? = nil) -> UIImage {
        let normalized = normalizedMarginCropRect(for: image, cacheKey: cacheKey)
        if normalized.origin.x < 0.01 && normalized.origin.y < 0.01 && normalized.width > 0.98 && normalized.height > 0.98 {
            return image
        }
        guard let cgImage = image.cgImage else { return image }
        let pixelRect = CGRect(
            x: normalized.origin.x * CGFloat(cgImage.width),
            y: normalized.origin.y * CGFloat(cgImage.height),
            width: normalized.width * CGFloat(cgImage.width),
            height: normalized.height * CGFloat(cgImage.height),
        ).integral
        guard let cropped = cgImage.cropping(to: pixelRect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    public func apply(adjustment: ColorAdjustment, to image: UIImage) -> UIImage {
        if adjustment.isDefault {
            return image
        }
        guard let cgImage = image.cgImage else { return image }
        var output = CIImage(cgImage: cgImage)

        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = output
        colorControls.brightness = Float(adjustment.brightness)
        colorControls.contrast = Float(adjustment.contrast)
        colorControls.saturation = adjustment.grayscale ? 0.0 : 1.0
        if let result = colorControls.outputImage {
            output = result
        }

        if adjustment.invertColors {
            let invert = CIFilter.colorInvert()
            invert.inputImage = output
            if let result = invert.outputImage {
                output = result
            }
        }

        if adjustment.warmth > 0.01 {
            let strength = CGFloat(min(max(adjustment.warmth, 0), 0.85))
            let red: CGFloat = 1.0
            let green: CGFloat = 1.0 - (0.12 * strength)
            let blue: CGFloat = 1.0 - (0.38 * strength)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = output
            matrix.rVector = CIVector(x: red, y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: green, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: blue, w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            if let result = matrix.outputImage {
                output = result
            }
        }

        guard let rendered = ciContext.createCGImage(output, from: output.extent) else {
            return image
        }
        return UIImage(cgImage: rendered, scale: image.scale, orientation: image.imageOrientation)
    }
}
