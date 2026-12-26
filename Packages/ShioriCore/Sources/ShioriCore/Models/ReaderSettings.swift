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
    /// Typography for text-only EPUBs (writing direction, font, size).
    public var textStyle: TextReadingStyle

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
        shelfAppearance: ShelfAppearance = .system,
        shelfLayout: ShelfLayout = .shelf,
        stackSeriesOnShelf: Bool = true,
        backgroundBrightnessDark: Bool = true,
        downloadQuality: DownloadQuality = .original,
        textStyle: TextReadingStyle = .init(),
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
        self.textStyle = textStyle
    }

    private enum CodingKeys: String, CodingKey {
        case interactionMode, readingDirection, layoutMode, transitionStyle, spreadMode
        case singleCoverPage, spreadShift, marginCropEnabled, loupeMagnification
        case tapZonesEnabled, keepScreenAwake, showPageNumberOverlay, colorAdjustment
        case shelfAppearance, shelfLayout, shelfTheme
        case stackSeriesOnShelf, backgroundBrightnessDark, downloadQuality, textStyle
    }

    /// Every field is decoded on its own: an unknown enum value (written by a newer version) or a wrong type falls back
    /// to that field's default and leaves the other settings alone.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func decode<Value: Decodable>(_ key: CodingKeys) -> Value? {
            try? container.decodeIfPresent(Value.self, forKey: key)
        }
        let legacy: ShelfTheme? = decode(.shelfTheme)
        let defaults = ReaderSettings()

        interactionMode = decode(.interactionMode) ?? defaults.interactionMode
        readingDirection = decode(.readingDirection) ?? defaults.readingDirection
        layoutMode = decode(.layoutMode) ?? defaults.layoutMode
        transitionStyle = decode(.transitionStyle) ?? defaults.transitionStyle
        spreadMode = decode(.spreadMode) ?? defaults.spreadMode
        singleCoverPage = decode(.singleCoverPage) ?? defaults.singleCoverPage
        spreadShift = decode(.spreadShift) ?? defaults.spreadShift
        marginCropEnabled = decode(.marginCropEnabled) ?? defaults.marginCropEnabled
        loupeMagnification = decode(.loupeMagnification) ?? defaults.loupeMagnification
        tapZonesEnabled = decode(.tapZonesEnabled) ?? defaults.tapZonesEnabled
        keepScreenAwake = decode(.keepScreenAwake) ?? defaults.keepScreenAwake
        showPageNumberOverlay = decode(.showPageNumberOverlay) ?? defaults.showPageNumberOverlay
        colorAdjustment = decode(.colorAdjustment) ?? defaults.colorAdjustment
        shelfAppearance = decode(.shelfAppearance) ?? legacy?.migrated.appearance ?? defaults.shelfAppearance
        shelfLayout = decode(.shelfLayout) ?? legacy?.migrated.layout ?? defaults.shelfLayout
        stackSeriesOnShelf = decode(.stackSeriesOnShelf) ?? defaults.stackSeriesOnShelf
        backgroundBrightnessDark = decode(.backgroundBrightnessDark) ?? defaults.backgroundBrightnessDark
        downloadQuality = decode(.downloadQuality) ?? defaults.downloadQuality
        textStyle = decode(.textStyle) ?? defaults.textStyle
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
        try container.encode(textStyle, forKey: .textStyle)
    }
}

extension ShelfTheme {
    /// The two settings that replaced the combined theme.
    fileprivate var migrated: (appearance: ShelfAppearance, layout: ShelfLayout) {
        switch self {
            case .walnutWood: (.walnut, .shelf)
            case .mapleWood: (.maple, .shelf)
            case .modernGrid: (.system, .grid)
            case .compactList: (.system, .list)
        }
    }
}
