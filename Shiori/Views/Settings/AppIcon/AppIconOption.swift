import Foundation

/// One selectable app icon. `rawValue` is the 1-based concept number (01…16) from the icon concept sheet.
///
/// Concept 02 (the red "S" ribbon) is the primary icon, so it is applied with `setAlternateIconName(nil)`.
/// Every other concept is an alternate icon named `AppIcon03`, `AppIcon04`, …
enum AppIconOption: Int, CaseIterable, Identifiable, Sendable {
    case bookmarkedBook = 1, ribbonS, mangaPanel, fox
    case moonlitReading, cat, bookshelf, crane
    case sunrise, brushRibbon, rabbit, maple
    case fuji, speechBubble, sakura, openPages

    static let defaultOption: AppIconOption = .ribbonS

    var id: Int {
        rawValue
    }

    var isDefault: Bool {
        self == Self.defaultOption
    }

    /// Argument for `UIApplication.setAlternateIconName(_:)`; `nil` selects the primary icon.
    var alternateIconName: String? {
        isDefault ? nil : Self.assetName(prefix: "AppIcon", number: rawValue)
    }

    /// Asset catalog image used for the in-app preview.
    var previewAssetName: String {
        Self.assetName(prefix: "IconPreview", number: rawValue)
    }

    var displayName: LocalizedStringResource {
        Self.displayNames[rawValue - 1]
    }

    /// Maps the name reported by UIKit back to an option. `nil` (primary icon) and any unknown name
    /// (e.g. an icon removed in a later release) resolve to the default option.
    init(alternateIconName: String?) {
        guard let alternateIconName,
              let match = Self.allCases.first(where: { $0.alternateIconName == alternateIconName })
        else {
            self = Self.defaultOption
            return
        }
        self = match
    }

    private static func assetName(prefix: String, number: Int) -> String {
        "\(prefix)\(String(format: "%02d", number))"
    }

    /// Indexed by `rawValue - 1`.
    private static let displayNames: [LocalizedStringResource] = [
        "しおりの本", "Sリボン", "マンガのコマ", "きつね",
        "月夜の読書", "ねこ", "本棚の背表紙", "折り鶴",
        "日の出", "筆のリボン", "うさぎ", "紅葉",
        "富士山", "吹き出し", "桜", "ひらく本",
    ]
}
