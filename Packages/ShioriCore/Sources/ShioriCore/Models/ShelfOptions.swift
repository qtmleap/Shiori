import SwiftUI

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
