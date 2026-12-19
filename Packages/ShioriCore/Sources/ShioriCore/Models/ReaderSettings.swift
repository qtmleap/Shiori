import SwiftUI

public enum ReadingDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case rtl
    case ltr

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rtl: return ShioriL10n.text("右開き")
        case .ltr: return ShioriL10n.text("左開き")
        }
    }

    public var shortLabel: String { label }
}

public enum ReaderLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case paged
    case webtoon

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .paged: return ShioriL10n.text("ページ")
        case .webtoon: return ShioriL10n.text("縦スクロール")
        }
    }
}

public enum PageTransitionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case curl
    case slide
    case fade

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .curl: return ShioriL10n.text("ページカール")
        case .slide: return ShioriL10n.text("スライド")
        case .fade: return ShioriL10n.text("フェード")
        }
    }
}

public enum SpreadMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case single
    case double

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return ShioriL10n.text("自動")
        case .single: return ShioriL10n.text("単ページ")
        case .double: return ShioriL10n.text("見開き")
        }
    }
}

public enum ColorFilterPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case normal
    case warmPaper
    case blueLightCut
    case crispManga
    case nightInvert

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .normal: return ShioriL10n.text("標準")
        case .warmPaper: return ShioriL10n.text("セピア")
        case .blueLightCut: return ShioriL10n.text("ブルーライトカット")
        case .crispManga: return ShioriL10n.text("高コントラスト")
        case .nightInvert: return ShioriL10n.text("色反転")
        }
    }

    public var shortLabel: String {
        switch self {
        case .normal: return ShioriL10n.text("標準")
        case .warmPaper: return ShioriL10n.text("セピア")
        case .blueLightCut: return ShioriL10n.text("暖色")
        case .crispManga: return ShioriL10n.text("くっきり")
        case .nightInvert: return ShioriL10n.text("反転")
        }
    }

    public var defaultAdjustment: ColorAdjustment {
        switch self {
        case .normal:
            return ColorAdjustment(preset: .normal, brightness: 0.0, contrast: 1.0, warmth: 0.0, invertColors: false, grayscale: false)
        case .warmPaper:
            return ColorAdjustment(preset: .warmPaper, brightness: -0.03, contrast: 1.04, warmth: 0.28, invertColors: false, grayscale: false)
        case .blueLightCut:
            return ColorAdjustment(preset: .blueLightCut, brightness: -0.08, contrast: 0.98, warmth: 0.45, invertColors: false, grayscale: false)
        case .crispManga:
            return ColorAdjustment(preset: .crispManga, brightness: 0.02, contrast: 1.28, warmth: 0.0, invertColors: false, grayscale: true)
        case .nightInvert:
            return ColorAdjustment(preset: .nightInvert, brightness: -0.05, contrast: 1.05, warmth: 0.1, invertColors: true, grayscale: false)
        }
    }
}

public struct ColorAdjustment: Codable, Equatable, Hashable, Sendable {
    public var preset: ColorFilterPreset
    public var brightness: Double
    public var contrast: Double
    public var warmth: Double
    public var invertColors: Bool
    public var grayscale: Bool

    public init(
        preset: ColorFilterPreset = .normal,
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        warmth: Double = 0.0,
        invertColors: Bool = false,
        grayscale: Bool = false
    ) {
        self.preset = preset
        self.brightness = brightness
        self.contrast = contrast
        self.warmth = warmth
        self.invertColors = invertColors
        self.grayscale = grayscale
    }

    public var isDefault: Bool {
        abs(brightness) < 0.005 &&
        abs(contrast - 1.0) < 0.005 &&
        warmth < 0.005 &&
        !invertColors &&
        !grayscale
    }
}

/// Visual color/material theme applied uniformly across the entire app.
public enum ShelfAppearance: String, Codable, CaseIterable, Identifiable, Sendable {
    case walnut
    case maple
    case system

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .walnut: return ShioriL10n.text("ウォールナット")
        case .maple: return ShioriL10n.text("メープル")
        case .system: return ShioriL10n.text("システム")
        }
    }

    public var icon: String {
        switch self {
        case .walnut: return "moon.fill"
        case .maple: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }
}

/// Spatial arrangement of books on the Bookshelf screen.
public enum ShelfLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case shelf
    case grid
    case list

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .shelf: return ShioriL10n.text("本棚")
        case .grid: return ShioriL10n.text("グリッド")
        case .list: return ShioriL10n.text("リスト")
        }
    }

    public var icon: String {
        switch self {
        case .shelf: return "books.vertical"
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

/// Legacy combined enum kept for decoding backward compatibility.
public enum ShelfTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case walnutWood
    case mapleWood
    case modernGrid
    case compactList

    public var id: String { rawValue }
}

public enum ReaderTapAction: Equatable, Sendable {
    case nextPage
    case previousPage
    case toggleHUD
}

/// Reader interaction preset inspired by iBunkoS, Kindle, and Apple Books.
public enum ReaderInteractionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case iBunkoS
    case kindle
    case books

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .iBunkoS: return "iBunkoS"
        case .kindle: return "Kindle"
        case .books: return "Books"
        }
    }

    public var recommendedTransition: PageTransitionStyle {
        switch self {
        case .iBunkoS: return .curl
        case .kindle: return .slide
        case .books: return .curl
        }
    }

    /// Resolves normalized tap coordinates (0...1, 0...1) into a reader action for this mode.
    public func tapAction(
        normalizedX x: Double,
        normalizedY y: Double,
        direction: ReadingDirection
    ) -> ReaderTapAction {
        switch self {
        case .kindle:
            // Kindle: top strip toggles HUD; generous 72% reading side advances; 28% opposite edge goes back
            if y < 0.18 { return .toggleHUD }
            if direction == .rtl {
                return x < 0.72 ? .nextPage : .previousPage
            } else {
                return x > 0.28 ? .nextPage : .previousPage
            }
        case .iBunkoS:
            // iBunkoS: balanced 28% / 44% / 28% left-center-right
            if x < 0.28 {
                return direction == .rtl ? .nextPage : .previousPage
            } else if x > 0.72 {
                return direction == .rtl ? .previousPage : .nextPage
            } else {
                return .toggleHUD
            }
        case .books:
            // Apple Books: wide 56% center HUD area with slim 22% outer edge tap zones
            if x < 0.22 {
                return direction == .rtl ? .nextPage : .previousPage
            } else if x > 0.78 {
                return direction == .rtl ? .previousPage : .nextPage
            } else {
                return .toggleHUD
            }
        }
    }
}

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

public struct ReaderSettings: Codable, Equatable, Sendable {
    public var interactionMode: ReaderInteractionMode
    public var readingDirection: ReadingDirection
    public var layoutMode: ReaderLayoutMode
    public var transitionStyle: PageTransitionStyle
    public var spreadMode: SpreadMode
    public var singleCoverPage: Bool
    public var spreadShift: Bool
    public var marginCropEnabled: Bool
    public var loupeMagnification: Double
    public var tapZonesEnabled: Bool
    public var keepScreenAwake: Bool
    public var showPageNumberOverlay: Bool
    public var colorAdjustment: ColorAdjustment
    public var shelfAppearance: ShelfAppearance
    public var shelfLayout: ShelfLayout
    public var stackSeriesOnShelf: Bool
    public var backgroundBrightnessDark: Bool
    public var downloadQuality: DownloadQuality

    public init(
        interactionMode: ReaderInteractionMode = .iBunkoS,
        readingDirection: ReadingDirection = .rtl,
        layoutMode: ReaderLayoutMode = .paged,
        transitionStyle: PageTransitionStyle = .curl,
        spreadMode: SpreadMode = .auto,
        singleCoverPage: Bool = true,
        spreadShift: Bool = false,
        marginCropEnabled: Bool = false,
        loupeMagnification: Double = 2.4,
        tapZonesEnabled: Bool = true,
        keepScreenAwake: Bool = true,
        showPageNumberOverlay: Bool = true,
        colorAdjustment: ColorAdjustment = .init(),
        shelfAppearance: ShelfAppearance = .maple,
        shelfLayout: ShelfLayout = .shelf,
        stackSeriesOnShelf: Bool = true,
        backgroundBrightnessDark: Bool = true,
        downloadQuality: DownloadQuality = .original
    ) {
        self.interactionMode = interactionMode
        self.readingDirection = readingDirection
        self.layoutMode = layoutMode
        self.transitionStyle = transitionStyle
        self.spreadMode = spreadMode
        self.singleCoverPage = singleCoverPage
        self.spreadShift = spreadShift
        self.marginCropEnabled = marginCropEnabled
        self.loupeMagnification = loupeMagnification
        self.tapZonesEnabled = tapZonesEnabled
        self.keepScreenAwake = keepScreenAwake
        self.showPageNumberOverlay = showPageNumberOverlay
        self.colorAdjustment = colorAdjustment
        self.shelfAppearance = shelfAppearance
        self.shelfLayout = shelfLayout
        self.stackSeriesOnShelf = stackSeriesOnShelf
        self.backgroundBrightnessDark = backgroundBrightnessDark
        self.downloadQuality = downloadQuality
    }

    private enum CodingKeys: String, CodingKey {
        case interactionMode, readingDirection, layoutMode, transitionStyle, spreadMode
        case singleCoverPage, spreadShift, marginCropEnabled, loupeMagnification
        case tapZonesEnabled, keepScreenAwake, showPageNumberOverlay, colorAdjustment
        case shelfAppearance, shelfLayout, shelfTheme
        case stackSeriesOnShelf, backgroundBrightnessDark, downloadQuality
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        interactionMode = try c.decodeIfPresent(ReaderInteractionMode.self, forKey: .interactionMode) ?? .iBunkoS
        readingDirection = try c.decodeIfPresent(ReadingDirection.self, forKey: .readingDirection) ?? .rtl
        layoutMode = try c.decodeIfPresent(ReaderLayoutMode.self, forKey: .layoutMode) ?? .paged
        transitionStyle = try c.decodeIfPresent(PageTransitionStyle.self, forKey: .transitionStyle) ?? .curl
        spreadMode = try c.decodeIfPresent(SpreadMode.self, forKey: .spreadMode) ?? .auto
        singleCoverPage = try c.decodeIfPresent(Bool.self, forKey: .singleCoverPage) ?? true
        spreadShift = try c.decodeIfPresent(Bool.self, forKey: .spreadShift) ?? false
        marginCropEnabled = try c.decodeIfPresent(Bool.self, forKey: .marginCropEnabled) ?? false
        loupeMagnification = try c.decodeIfPresent(Double.self, forKey: .loupeMagnification) ?? 2.4
        tapZonesEnabled = try c.decodeIfPresent(Bool.self, forKey: .tapZonesEnabled) ?? true
        keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        showPageNumberOverlay = try c.decodeIfPresent(Bool.self, forKey: .showPageNumberOverlay) ?? true
        colorAdjustment = try c.decodeIfPresent(ColorAdjustment.self, forKey: .colorAdjustment) ?? .init()
        stackSeriesOnShelf = try c.decodeIfPresent(Bool.self, forKey: .stackSeriesOnShelf) ?? true
        backgroundBrightnessDark = try c.decodeIfPresent(Bool.self, forKey: .backgroundBrightnessDark) ?? true
        downloadQuality = try c.decodeIfPresent(DownloadQuality.self, forKey: .downloadQuality) ?? .original

        if let app = try c.decodeIfPresent(ShelfAppearance.self, forKey: .shelfAppearance),
           let lay = try c.decodeIfPresent(ShelfLayout.self, forKey: .shelfLayout) {
            shelfAppearance = app
            shelfLayout = lay
        } else if let legacy = try c.decodeIfPresent(ShelfTheme.self, forKey: .shelfTheme) {
            switch legacy {
            case .walnutWood:
                shelfAppearance = .walnut
                shelfLayout = .shelf
            case .mapleWood:
                shelfAppearance = .maple
                shelfLayout = .shelf
            case .modernGrid:
                shelfAppearance = .system
                shelfLayout = .grid
            case .compactList:
                shelfAppearance = .system
                shelfLayout = .list
            }
        } else {
            shelfAppearance = .maple
            shelfLayout = .shelf
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(interactionMode, forKey: .interactionMode)
        try c.encode(readingDirection, forKey: .readingDirection)
        try c.encode(layoutMode, forKey: .layoutMode)
        try c.encode(transitionStyle, forKey: .transitionStyle)
        try c.encode(spreadMode, forKey: .spreadMode)
        try c.encode(singleCoverPage, forKey: .singleCoverPage)
        try c.encode(spreadShift, forKey: .spreadShift)
        try c.encode(marginCropEnabled, forKey: .marginCropEnabled)
        try c.encode(loupeMagnification, forKey: .loupeMagnification)
        try c.encode(tapZonesEnabled, forKey: .tapZonesEnabled)
        try c.encode(keepScreenAwake, forKey: .keepScreenAwake)
        try c.encode(showPageNumberOverlay, forKey: .showPageNumberOverlay)
        try c.encode(colorAdjustment, forKey: .colorAdjustment)
        try c.encode(shelfAppearance, forKey: .shelfAppearance)
        try c.encode(shelfLayout, forKey: .shelfLayout)
        try c.encode(stackSeriesOnShelf, forKey: .stackSeriesOnShelf)
        try c.encode(backgroundBrightnessDark, forKey: .backgroundBrightnessDark)
        try c.encode(downloadQuality, forKey: .downloadQuality)
    }
}
