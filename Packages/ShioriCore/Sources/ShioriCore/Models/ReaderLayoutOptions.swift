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
