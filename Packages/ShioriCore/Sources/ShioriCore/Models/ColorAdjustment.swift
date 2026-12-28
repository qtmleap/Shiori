import SwiftUI

public enum ColorFilterPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case normal
    case warmPaper
    case blueLightCut
    case crispManga
    case nightInvert

    public var id: String {
        rawValue
    }

    public var label: String {
        switch self {
            case .normal: ShioriL10n.text("標準")
            case .warmPaper: ShioriL10n.text("セピア")
            case .blueLightCut: ShioriL10n.text("ブルーライトカット")
            case .crispManga: ShioriL10n.text("高コントラスト")
            case .nightInvert: ShioriL10n.text("色反転")
        }
    }

    public var shortLabel: String {
        switch self {
            case .normal: ShioriL10n.text("標準")
            case .warmPaper: ShioriL10n.text("セピア")
            case .blueLightCut: ShioriL10n.text("暖色")
            case .crispManga: ShioriL10n.text("くっきり")
            case .nightInvert: ShioriL10n.text("反転")
        }
    }

    public var defaultAdjustment: ColorAdjustment {
        switch self {
            case .normal:
                ColorAdjustment(
                    preset: .normal,
                    brightness: 0.0,
                    contrast: 1.0,
                    warmth: 0.0,
                    invertColors: false,
                    grayscale: false,
                )
            case .warmPaper:
                ColorAdjustment(
                    preset: .warmPaper,
                    brightness: -0.03,
                    contrast: 1.04,
                    warmth: 0.28,
                    invertColors: false,
                    grayscale: false,
                )
            case .blueLightCut:
                ColorAdjustment(
                    preset: .blueLightCut,
                    brightness: -0.08,
                    contrast: 0.98,
                    warmth: 0.45,
                    invertColors: false,
                    grayscale: false,
                )
            case .crispManga:
                ColorAdjustment(
                    preset: .crispManga,
                    brightness: 0.02,
                    contrast: 1.28,
                    warmth: 0.0,
                    invertColors: false,
                    grayscale: true,
                )
            case .nightInvert:
                ColorAdjustment(
                    preset: .nightInvert,
                    brightness: -0.05,
                    contrast: 1.05,
                    warmth: 0.1,
                    invertColors: true,
                    grayscale: false,
                )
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
        grayscale: Bool = false,
    ) {
        self.preset = preset
        self.brightness = brightness
        self.contrast = contrast
        self.warmth = warmth
        self.invertColors = invertColors
        self.grayscale = grayscale
    }

    /// Lenient like `ReaderSettings`: an unknown preset keeps the stored slider values.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func decode<Value: Decodable>(_ key: CodingKeys) -> Value? {
            try? container.decodeIfPresent(Value.self, forKey: key)
        }
        self.init()
        preset = decode(.preset) ?? preset
        brightness = decode(.brightness) ?? brightness
        contrast = decode(.contrast) ?? contrast
        warmth = decode(.warmth) ?? warmth
        invertColors = decode(.invertColors) ?? invertColors
        grayscale = decode(.grayscale) ?? grayscale
    }

    public var isDefault: Bool {
        abs(brightness) < 0.005 &&
            abs(contrast - 1.0) < 0.005 &&
            warmth < 0.005 &&
            !invertColors &&
            !grayscale
    }
}
