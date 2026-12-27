import Foundation

public enum EPUBParserError: LocalizedError {
    case unreadableArchive
    case missingContainer
    case missingOPF
    case emptyBook
    case unreadablePDF
    case passwordProtectedPDF

    public var errorDescription: String? {
        switch self {
            case .unreadableArchive: ShioriL10n.text("EPUB / ZIP アーカイブを開けませんでした。")
            case .missingContainer: ShioriL10n.text("EPUB の container.xml が見つかりませんでした。")
            case .missingOPF: ShioriL10n.text("EPUB のパッケージ定義 (.opf) が読み込めませんでした。")
            case .emptyBook: ShioriL10n.text("この書籍に表示可能なページが見つかりませんでした。")
            case .unreadablePDF: ShioriL10n.text("PDF を開けませんでした。")
            case .passwordProtectedPDF: ShioriL10n.text("パスワードで保護された PDF は開けません。")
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
    /// For a page of a PDF, `archivePath` is merely a unique name.
    case image(archivePath: String)
    /// `rubyAnnotations` refer to `body`, sorted by location and never overlapping.
    case text(title: String?, body: String, rubyAnnotations: [EPUBRubyAnnotation] = [])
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
    /// Series and volume as stated by a comic archive's `ComicInfo.xml`; `nil` for EPUBs.
    public var series: String?
    public var volumeNumber: Double?

    public init(
        title: String? = nil,
        author: String? = nil,
        language: String? = nil,
        pageProgressionDirection: ReadingDirection? = nil,
        isFixedLayout: Bool = false,
        coverImagePath: String? = nil,
        series: String? = nil,
        volumeNumber: Double? = nil,
    ) {
        self.title = title
        self.author = author
        self.language = language
        self.pageProgressionDirection = pageProgressionDirection
        self.isFixedLayout = isFixedLayout
        self.coverImagePath = coverImagePath
        self.series = series
        self.volumeNumber = volumeNumber
    }
}
