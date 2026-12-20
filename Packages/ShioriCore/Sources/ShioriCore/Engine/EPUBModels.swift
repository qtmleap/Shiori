import Foundation

public enum EPUBParserError: LocalizedError {
    case unreadableArchive
    case missingContainer
    case missingOPF
    case emptyBook

    public var errorDescription: String? {
        switch self {
        case .unreadableArchive: return ShioriL10n.text("EPUB / ZIP アーカイブを開けませんでした。")
        case .missingContainer: return ShioriL10n.text("EPUB の container.xml が見つかりませんでした。")
        case .missingOPF: return ShioriL10n.text("EPUB のパッケージ定義 (.opf) が読み込めませんでした。")
        case .emptyBook: return ShioriL10n.text("この書籍に表示可能なページが見つかりませんでした。")
        }
    }
}

public struct EPUBTOCEntry: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let title: String
    public let pageIndex: Int

    public init(title: String, pageIndex: Int) {
        self.title = title
        self.pageIndex = pageIndex
    }
}

public enum EPUBPageContent: Hashable, Sendable {
    case image(archivePath: String)
    case text(title: String?, body: String)
}

public struct EPUBPage: Identifiable, Hashable, Sendable {
    public let id: Int
    public let content: EPUBPageContent
    public let sourceHref: String?
    public let spreadHint: String?

    public init(id: Int, content: EPUBPageContent, sourceHref: String?, spreadHint: String?) {
        self.id = id
        self.content = content
        self.sourceHref = sourceHref
        self.spreadHint = spreadHint
    }
}

public struct EPUBMetadata: Sendable {
    public var title: String?
    public var author: String?
    public var language: String?
    public var pageProgressionDirection: ReadingDirection?
    public var isFixedLayout: Bool
    public var coverImagePath: String?

    public init(
        title: String? = nil,
        author: String? = nil,
        language: String? = nil,
        pageProgressionDirection: ReadingDirection? = nil,
        isFixedLayout: Bool = false,
        coverImagePath: String? = nil
    ) {
        self.title = title
        self.author = author
        self.language = language
        self.pageProgressionDirection = pageProgressionDirection
        self.isFixedLayout = isFixedLayout
        self.coverImagePath = coverImagePath
    }
}
