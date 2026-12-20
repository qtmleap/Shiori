import SwiftUI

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
