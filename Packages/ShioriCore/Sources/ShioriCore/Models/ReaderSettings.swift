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
        downloadQuality: DownloadQuality = .original,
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
        let container = try decoder.container(keyedBy: CodingKeys.self)
        interactionMode = try container.decodeIfPresent(ReaderInteractionMode.self, forKey: .interactionMode) ?? .iBunkoS
        readingDirection = try container.decodeIfPresent(ReadingDirection.self, forKey: .readingDirection) ?? .rtl
        layoutMode = try container.decodeIfPresent(ReaderLayoutMode.self, forKey: .layoutMode) ?? .paged
        transitionStyle = try container.decodeIfPresent(PageTransitionStyle.self, forKey: .transitionStyle) ?? .curl
        spreadMode = try container.decodeIfPresent(SpreadMode.self, forKey: .spreadMode) ?? .auto
        singleCoverPage = try container.decodeIfPresent(Bool.self, forKey: .singleCoverPage) ?? true
        spreadShift = try container.decodeIfPresent(Bool.self, forKey: .spreadShift) ?? false
        marginCropEnabled = try container.decodeIfPresent(Bool.self, forKey: .marginCropEnabled) ?? false
        loupeMagnification = try container.decodeIfPresent(Double.self, forKey: .loupeMagnification) ?? 2.4
        tapZonesEnabled = try container.decodeIfPresent(Bool.self, forKey: .tapZonesEnabled) ?? true
        keepScreenAwake = try container.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        showPageNumberOverlay = try container.decodeIfPresent(Bool.self, forKey: .showPageNumberOverlay) ?? true
        colorAdjustment = try container.decodeIfPresent(ColorAdjustment.self, forKey: .colorAdjustment) ?? .init()
        stackSeriesOnShelf = try container.decodeIfPresent(Bool.self, forKey: .stackSeriesOnShelf) ?? true
        backgroundBrightnessDark = try container.decodeIfPresent(Bool.self, forKey: .backgroundBrightnessDark) ?? true
        downloadQuality = try container.decodeIfPresent(DownloadQuality.self, forKey: .downloadQuality) ?? .original

        if let app = try container.decodeIfPresent(ShelfAppearance.self, forKey: .shelfAppearance),
           let lay = try container.decodeIfPresent(ShelfLayout.self, forKey: .shelfLayout)
        {
            shelfAppearance = app
            shelfLayout = lay
        } else if let legacy = try container.decodeIfPresent(ShelfTheme.self, forKey: .shelfTheme) {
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
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(interactionMode, forKey: .interactionMode)
        try container.encode(readingDirection, forKey: .readingDirection)
        try container.encode(layoutMode, forKey: .layoutMode)
        try container.encode(transitionStyle, forKey: .transitionStyle)
        try container.encode(spreadMode, forKey: .spreadMode)
        try container.encode(singleCoverPage, forKey: .singleCoverPage)
        try container.encode(spreadShift, forKey: .spreadShift)
        try container.encode(marginCropEnabled, forKey: .marginCropEnabled)
        try container.encode(loupeMagnification, forKey: .loupeMagnification)
        try container.encode(tapZonesEnabled, forKey: .tapZonesEnabled)
        try container.encode(keepScreenAwake, forKey: .keepScreenAwake)
        try container.encode(showPageNumberOverlay, forKey: .showPageNumberOverlay)
        try container.encode(colorAdjustment, forKey: .colorAdjustment)
        try container.encode(shelfAppearance, forKey: .shelfAppearance)
        try container.encode(shelfLayout, forKey: .shelfLayout)
        try container.encode(stackSeriesOnShelf, forKey: .stackSeriesOnShelf)
        try container.encode(backgroundBrightnessDark, forKey: .backgroundBrightnessDark)
        try container.encode(downloadQuality, forKey: .downloadQuality)
    }
}
