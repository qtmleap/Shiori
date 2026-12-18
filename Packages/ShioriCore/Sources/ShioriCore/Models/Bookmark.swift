import SwiftUI

public enum BookmarkRibbonColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case crimson
    case indigo
    case matcha
    case amber
    case wisteria

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .crimson: return ShioriL10n.text("朱色")
        case .indigo: return ShioriL10n.text("藍色")
        case .matcha: return ShioriL10n.text("抹茶")
        case .amber: return ShioriL10n.text("山吹")
        case .wisteria: return ShioriL10n.text("藤色")
        }
    }

    public var color: Color {
        switch self {
        case .crimson: return Color(red: 0.78, green: 0.24, blue: 0.22)
        case .indigo: return Color(red: 0.18, green: 0.34, blue: 0.56)
        case .matcha: return Color(red: 0.32, green: 0.52, blue: 0.30)
        case .amber: return Color(red: 0.85, green: 0.60, blue: 0.14)
        case .wisteria: return Color(red: 0.48, green: 0.35, blue: 0.66)
        }
    }
}

public struct ShioriBookmark: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let bookId: String
    public var bookTitle: String
    public var pageIndex: Int
    public var totalPages: Int
    public var chapterTitle: String?
    public var note: String
    public var ribbonColor: BookmarkRibbonColor
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        bookId: String,
        bookTitle: String,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String? = nil,
        note: String = "",
        ribbonColor: BookmarkRibbonColor = .crimson,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.bookTitle = bookTitle
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.chapterTitle = chapterTitle
        self.note = note
        self.ribbonColor = ribbonColor
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var pageLabel: String {
        if totalPages > 0 {
            return "P.\(pageIndex + 1) / \(totalPages)"
        }
        return "P.\(pageIndex + 1)"
    }
}

public struct ReadingHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let bookId: String
    public var bookTitle: String
    public var pageIndex: Int
    public var totalPages: Int
    public var readAt: Date

    public init(
        id: String = UUID().uuidString,
        bookId: String,
        bookTitle: String,
        pageIndex: Int,
        totalPages: Int,
        readAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.bookTitle = bookTitle
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.readAt = readAt
    }
}
