import SwiftUI

/// Download image optimization preset applied on-device after fetching an EPUB from Jellyfin.
public enum DownloadQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case original
    case high
    case standard
    case compact
    case ultraCompact

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .original: return ShioriL10n.text("オリジナル")
        case .high: return ShioriL10n.text("高画質")
        case .standard: return ShioriL10n.text("標準")
        case .compact: return ShioriL10n.text("軽量")
        case .ultraCompact: return ShioriL10n.text("超軽量")
        }
    }

    /// Monotonic compression tier used to avoid re-compressing a book at the same or looser quality.
    public var compressionRank: Int {
        switch self {
        case .original: return 0
        case .high: return 1
        case .standard: return 2
        case .compact: return 3
        case .ultraCompact: return 4
        }
    }

    /// Fallback maximum pixel dimension along the longest edge when no display profile is supplied
    /// (0 preserves original pixel resolution).
    public var maxPixelDimension: Int {
        switch self {
        case .original, .high: return 0
        case .standard, .compact, .ultraCompact: return 1920
        }
    }

    /// HEIC lossy compression quality (`0.0...1.0`) for monochrome/general manga pages.
    public var heicCompressionQuality: Double {
        switch self {
        case .original: return 1.0
        case .high: return 0.65
        case .standard: return 0.55
        case .compact: return 0.45
        case .ultraCompact: return 0.35
        }
    }

    /// Minimum HEIC quality preserved for color pages (covers / opening color spreads).
    public var colorPageHEICQuality: Double {
        switch self {
        case .original: return 1.0
        case .high: return 0.75
        case .standard, .compact, .ultraCompact: return 0.70
        }
    }

    /// JPEG fallback quality (`0.0...1.0`) when HEIC encoding is unavailable.
    public var jpegCompressionQuality: Double {
        switch self {
        case .original: return 1.0
        case .high: return 0.85
        case .standard: return 0.78
        case .compact: return 0.72
        case .ultraCompact: return 0.62
        }
    }
}
