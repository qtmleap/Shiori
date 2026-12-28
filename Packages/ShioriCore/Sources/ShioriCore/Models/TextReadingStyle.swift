import Foundation

/// Typography preferences for text-only (reflowable) EPUBs.
///
/// Persisted inside `ReaderSettings`. Decoding is lenient: missing or malformed keys fall back to defaults, an unknown
/// font name falls back to `.mincho`, and `size` is always clamped into `sizeRange`.
public struct TextReadingStyle: Codable, Equatable, Hashable, Sendable {
    /// Typeface family used to render body text.
    public enum Font: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
        /// 明朝体 (serif).
        case mincho
        /// ゴシック体 (sans-serif).
        case gothic
        /// 丸ゴシック (rounded sans-serif).
        case rounded

        public var id: String {
            rawValue
        }

        public var label: String {
            switch self {
                case .mincho: ShioriL10n.text("明朝体")
                case .gothic: ShioriL10n.text("ゴシック体")
                case .rounded: ShioriL10n.text("丸ゴシック")
            }
        }
    }

    public static let sizeRange: ClosedRange<Int> = 12 ... 36
    public static let defaultSize = 18

    /// `true` = 縦書き (vertical writing), `false` = 横書き.
    public var vertical: Bool
    public var font: Font
    /// Body font size in points, always within `sizeRange`.
    public var size: Int {
        didSet { size = Self.clampedSize(size) }
    }

    public init(vertical: Bool = true, font: Font = .mincho, size: Int = TextReadingStyle.defaultSize) {
        self.vertical = vertical
        self.font = font
        self.size = Self.clampedSize(size)
    }

    public static func clampedSize(_ value: Int) -> Int {
        min(max(value, sizeRange.lowerBound), sizeRange.upperBound)
    }

    /// Whether `size` can still be increased / decreased.
    public var canIncreaseSize: Bool {
        size < Self.sizeRange.upperBound
    }

    public var canDecreaseSize: Bool {
        size > Self.sizeRange.lowerBound
    }

    private enum CodingKeys: String, CodingKey {
        case vertical, font, size
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        vertical = (try? container.decodeIfPresent(Bool.self, forKey: .vertical)) ?? true
        font = (try? container.decodeIfPresent(Font.self, forKey: .font)) ?? .mincho
        let rawSize = (try? container.decodeIfPresent(Int.self, forKey: .size)) ?? Self.defaultSize
        size = Self.clampedSize(rawSize)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(vertical, forKey: .vertical)
        try container.encode(font, forKey: .font)
        try container.encode(size, forKey: .size)
    }
}
