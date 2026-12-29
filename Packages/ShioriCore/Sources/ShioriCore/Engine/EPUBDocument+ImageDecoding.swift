import Foundation
import ImageIO
import UIKit

extension EPUBDocument {
    /// A decoded page that is already in memory.
    ///
    /// `@unchecked Sendable`: both properties are immutable and the bitmap is never mutated after decoding.
    public struct CachedPageImageStatus: @unchecked Sendable {
        public let image: UIImage
        /// `false` when decoding the page again would give a sharper bitmap for the requested size.
        public let satisfiesTarget: Bool
    }

    // MARK: Cache status

    /// Pixel longest side of a `UIImage` (`cgImage` backing pixels when available, else `size * scale`).
    public nonisolated static func pixelLongestSide(of image: UIImage) -> CGFloat {
        if let cgImage = image.cgImage {
            return CGFloat(max(cgImage.width, cgImage.height))
        }
        return max(image.size.width, image.size.height) * image.scale
    }

    /// Returns the highest-resolution cached image for `index` along with whether it already satisfies
    /// `targetMaxPixelDimension`. The known source size is taken into account, so a small original is never
    /// decoded again. Synchronous and safe on the main thread.
    public func cachedPageImageStatus(
        at index: Int,
        targetMaxPixelDimension: CGFloat,
    ) -> CachedPageImageStatus? {
        guard pages.indices.contains(index) else { return nil }
        let number = NSNumber(value: index)
        let hits = [hiResCache.object(forKey: number), imageCache.object(forKey: number)].compactMap(\.self)
        guard let best = hits.max(by: { $0.requestedMaxPixel < $1.requestedMaxPixel }) else { return nil }
        let target = Int(min(max(targetMaxPixelDimension, 1).rounded(.up), 4096))
        let required = effectiveMaxPixel(for: index, requested: target)
        let satisfies = best.requestedMaxPixel >= required
            || Int(Self.pixelLongestSide(of: best.image).rounded(.up)) >= required
        return CachedPageImageStatus(image: best.image, satisfiesTarget: satisfies)
    }

    /// `requested`, lowered to the source's longest side when that is known.
    func effectiveMaxPixel(for index: Int, requested: Int) -> Int {
        sourceMaxPixelState.withLock { $0[index] }.map { min(requested, $0) } ?? requested
    }

    // MARK: ImageIO helpers

    /// Decodes and downsamples (never upscales) with `kCGImageSourceShouldCacheImmediately`, so the expensive
    /// decode happens on the calling (background) thread instead of at first draw on the main thread.
    static func decodeImage(
        from data: Data,
        maxPixelDimension: CGFloat,
    ) -> (image: UIImage, sourceSize: CGSize?)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            guard let image = UIImage(data: data) else { return nil }
            return (image, image.size)
        }
        let sourceSize = orientedSize(of: source)
        var target = Int(max(maxPixelDimension, 1).rounded(.up))
        if let sourceSize {
            target = min(target, max(Int(max(sourceSize.width, sourceSize.height)), 1))
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return (UIImage(cgImage: cgImage), sourceSize)
        }
        guard let image = UIImage(data: data) else { return nil }
        return (image, sourceSize ?? image.size)
    }

    static func imageSize(from data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return orientedSize(of: source)
    }

    private static func orientedSize(of source: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0
        else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5 ... 8).contains(orientation) {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }
}
