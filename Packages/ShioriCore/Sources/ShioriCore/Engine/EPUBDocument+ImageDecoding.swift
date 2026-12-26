import Foundation
import ImageIO
import UIKit

extension EPUBDocument {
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
