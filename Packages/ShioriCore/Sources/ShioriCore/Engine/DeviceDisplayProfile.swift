import Foundation
import UIKit

/// Physical pixel characteristics of the current device used to size downloaded manga pages
/// cleanly to native display density without wasting pixels.
public struct DeviceDisplayProfile: Sendable, Equatable {
    public let shortEdgePx: Int
    public let longEdgePx: Int
    public let isPad: Bool

    public init(shortEdgePx: Int, longEdgePx: Int, isPad: Bool) {
        let shortEdge = max(shortEdgePx, 1)
        let longEdge = max(longEdgePx, shortEdge)
        self.shortEdgePx = shortEdge
        self.longEdgePx = longEdge
        self.isPad = isPad
    }

    /// Captures the active device's native pixel bounds on the main actor.
    @MainActor
    public static func current() -> DeviceDisplayProfile {
        let nativeSize: CGSize = {
            if let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first
            {
                return scene.screen.nativeBounds.size
            }
            return UIScreen.main.nativeBounds.size
        }()
        let width = Int(nativeSize.width.rounded())
        let height = Int(nativeSize.height.rounded())
        return DeviceDisplayProfile(
            shortEdgePx: min(width, height),
            longEdgePx: max(width, height),
            isPad: UIDevice.current.userInterfaceIdiom == .pad,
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
        quality: DownloadQuality,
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
