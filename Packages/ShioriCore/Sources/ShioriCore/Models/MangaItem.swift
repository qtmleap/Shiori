import Foundation

public enum BookSource: String, Codable, Hashable, Sendable {
    case jellyfin
    case local
    case sample
}

public enum DownloadState: Equatable, Hashable, Sendable {
    case notDownloaded
    case downloading(progress: Double)
    case downloaded
    case failed(String)

    public var isDownloaded: Bool {
        if case .downloaded = self { return true }
        return false
    }
}

public struct MangaItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var seriesName: String?
    public var volumeNumber: Double?
    public var author: String?
    public var overview: String?
    public var source: BookSource

    public var jellyfinItemId: String?
    public var jellyfinParentId: String?
    public var primaryImageTag: String?
    public var serverURL: String?

    public var localFileName: String?
    public var fileExtension: String
    public var fileSizeBytes: Int64?

    public var currentPage: Int
    public var totalPages: Int
    public var isCompleted: Bool
    public var isFavorite: Bool
    public var lastReadDate: Date?
    public var dateAdded: Date

    public var preferredDirection: ReadingDirection?
    public var singleCoverOverride: Bool?
    public var spreadShiftOverride: Bool?

    public var shelfIds: [String]
    public var tags: [String]
    public var genres: [String]
    public var publicationYear: Int?

    public init(
        id: String = UUID().uuidString,
        title: String,
        seriesName: String? = nil,
        volumeNumber: Double? = nil,
        author: String? = nil,
        overview: String? = nil,
        source: BookSource = .local,
        jellyfinItemId: String? = nil,
        jellyfinParentId: String? = nil,
        primaryImageTag: String? = nil,
        serverURL: String? = nil,
        localFileName: String? = nil,
        fileExtension: String = "epub",
        fileSizeBytes: Int64? = nil,
        currentPage: Int = 0,
        totalPages: Int = 0,
        isCompleted: Bool = false,
        isFavorite: Bool = false,
        lastReadDate: Date? = nil,
        dateAdded: Date = Date(),
        preferredDirection: ReadingDirection? = nil,
        singleCoverOverride: Bool? = nil,
        spreadShiftOverride: Bool? = nil,
        shelfIds: [String] = [],
        tags: [String] = [],
        genres: [String] = [],
        publicationYear: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.seriesName = seriesName
        self.volumeNumber = volumeNumber
        self.author = author
        self.overview = overview
        self.source = source
        self.jellyfinItemId = jellyfinItemId
        self.jellyfinParentId = jellyfinParentId
        self.primaryImageTag = primaryImageTag
        self.serverURL = serverURL
        self.localFileName = localFileName
        self.fileExtension = fileExtension
        self.fileSizeBytes = fileSizeBytes
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.isCompleted = isCompleted
        self.isFavorite = isFavorite
        self.lastReadDate = lastReadDate
        self.dateAdded = dateAdded
        self.preferredDirection = preferredDirection
        self.singleCoverOverride = singleCoverOverride
        self.spreadShiftOverride = spreadShiftOverride
        self.shelfIds = shelfIds
        self.tags = tags
        self.genres = genres
        self.publicationYear = publicationYear
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, seriesName, volumeNumber, author, overview, source
        case jellyfinItemId, jellyfinParentId, primaryImageTag, serverURL
        case localFileName, fileExtension, fileSizeBytes
        case currentPage, totalPages, isCompleted, isFavorite, lastReadDate, dateAdded
        case preferredDirection, singleCoverOverride, spreadShiftOverride
        case shelfIds, tags, genres, publicationYear
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        seriesName = try c.decodeIfPresent(String.self, forKey: .seriesName)
        volumeNumber = try c.decodeIfPresent(Double.self, forKey: .volumeNumber)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        source = try c.decodeIfPresent(BookSource.self, forKey: .source) ?? .local
        jellyfinItemId = try c.decodeIfPresent(String.self, forKey: .jellyfinItemId)
        jellyfinParentId = try c.decodeIfPresent(String.self, forKey: .jellyfinParentId)
        primaryImageTag = try c.decodeIfPresent(String.self, forKey: .primaryImageTag)
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL)
        localFileName = try c.decodeIfPresent(String.self, forKey: .localFileName)
        fileExtension = try c.decodeIfPresent(String.self, forKey: .fileExtension) ?? "epub"
        fileSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        currentPage = try c.decodeIfPresent(Int.self, forKey: .currentPage) ?? 0
        totalPages = try c.decodeIfPresent(Int.self, forKey: .totalPages) ?? 0
        isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        lastReadDate = try c.decodeIfPresent(Date.self, forKey: .lastReadDate)
        dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
        preferredDirection = try c.decodeIfPresent(ReadingDirection.self, forKey: .preferredDirection)
        singleCoverOverride = try c.decodeIfPresent(Bool.self, forKey: .singleCoverOverride)
        spreadShiftOverride = try c.decodeIfPresent(Bool.self, forKey: .spreadShiftOverride)
        shelfIds = try c.decodeIfPresent([String].self, forKey: .shelfIds) ?? []
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        publicationYear = try c.decodeIfPresent(Int.self, forKey: .publicationYear)
    }

    public var progress: Double {
        guard totalPages > 0 else { return isCompleted ? 1.0 : 0.0 }
        if isCompleted { return 1.0 }
        return min(max(Double(currentPage + 1) / Double(totalPages), 0.0), 1.0)
    }

    public var isUnread: Bool {
        currentPage == 0 && !isCompleted && lastReadDate == nil
    }

    public var isReading: Bool {
        !isUnread && !isCompleted
    }

    /// Clean display title without trailing publisher/edition/bonus brackets
    /// e.g. "ゆるキャン△ ６巻【Amazon.co.jp限定...】 (まんがタイムKRコミックス)" -> "ゆるキャン△ ６巻"
    public var displayTitle: String {
        Self.stripPublisherSuffixes(from: title)
    }

    public var displaySeriesName: String {
        if let series = seriesName?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
            return Self.stripPublisherSuffixes(from: series)
        }
        return Self.inferSeriesName(from: title)
    }

    /// Extracts publisher/imprint label from trailing parentheses when Jellyfin genres are absent
    /// e.g. "ゆるキャン△ １巻 (まんがタイムKRコミックス)" -> "まんがタイムKRコミックス"
    public var inferredImprint: String? {
        let pattern = #"[\(（]([^)）]*(?:コミックス|コミック|BOOKS|文庫|新書|単行本|マガジン|ジャンプ|サンデー|チャンピオン|ヤング|電撃|角川|講談社|集英社|小学館|スクウェア|白泉社|秋田書店|芳文社|メディアワークス|将棋)[^)）]*)[\)）]\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(title.startIndex..., in: title)
        guard let match = regex.firstMatch(in: title, options: [], range: range),
              match.numberOfRanges > 1,
              let innerRange = Range(match.range(at: 1), in: title) else {
            return nil
        }
        let value = String(title[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Normalizes full-width digits/spaces and strips trailing Japanese publisher/ASIN labels
    /// e.g. "あいうら(1) (角川コミックス・エース・エクストラ)" -> series "あいうら", volume 1
    /// e.g. "１Ｆの騎士　１巻 (ＦＵＺコミックス)" -> series "１Ｆの騎士", volume 1
    public static func stripPublisherSuffixes(from title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove trailing [B09MQ7YQZ2] or (Japanese Edition) or (○○コミックス...) labels
        let trailingPatterns = [
            #"\s*[-–—]?\s*\[[A-Z0-9]{6,}\]\s*$"#,
            #"\s*【[^】]*】\s*$"#,
            #"\s*[\(（][^)）]*(?:コミックス|コミック|BOOKS|文庫|新書|単行本|マガジン|ジャンプ|サンデー|チャンピオン|ヤング|電撃|角川|講談社|集英社|小学館|スクウェア|白泉社|秋田書店|芳文社|メディアワークス|Edition)[^)）]*[\)）]\s*$"#
        ]
        var changed = true
        while changed {
            changed = false
            for pattern in trailingPatterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    let range = NSRange(s.startIndex..., in: s)
                    let replaced = regex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !replaced.isEmpty && replaced.count < s.count {
                        s = replaced
                        changed = true
                    }
                }
            }
        }
        return s
    }

    private static func normalizeDigits(_ string: String) -> String {
        string.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? string
    }

    public static func inferSeriesName(from title: String) -> String {
        var cleaned = stripPublisherSuffixes(from: title)
        let normalized = normalizeDigits(cleaned)
        let patterns = [
            #"\s*(第\s*\d+\s*[巻話集]|\d+\s*[巻話集])$"#,
            #"\s*(Vol\.?\s*\d+|v\d+|#\d+)$"#,
            #"\s*[\(（\[]\s*\d+(?:\.\d+)?\s*[\)）\]]$"#,
            #"\s+\d{1,3}$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(normalized.startIndex..., in: normalized)
                if let match = regex.firstMatch(in: normalized, options: [], range: range),
                   let swiftRange = Range(match.range, in: normalized) {
                    let prefixLen = normalized.distance(from: normalized.startIndex, to: swiftRange.lowerBound)
                    if prefixLen > 0, prefixLen <= cleaned.count {
                        let cutIndex = cleaned.index(cleaned.startIndex, offsetBy: prefixLen)
                        let candidate = String(cleaned[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !candidate.isEmpty {
                            cleaned = candidate
                            break
                        }
                    }
                }
            }
        }
        return cleaned
    }

    public static func inferVolumeNumber(from title: String) -> Double? {
        let stripped = normalizeDigits(stripPublisherSuffixes(from: title))
        let patterns = [
            #"(?:第\s*|Vol\.?\s*|v|#)(\d+(?:\.\d+)?)\s*(?:巻|話|集)?$"#,
            #"(\d+(?:\.\d+)?)\s*(?:巻|話|集)$"#,
            #"[\(\[]\s*(\d+(?:\.\d+)?)\s*[\)\]]$"#,
            #"\s+(\d{1,3}(?:\.\d+)?)$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(stripped.startIndex..., in: stripped)
            if let match = regex.firstMatch(in: stripped, options: [], range: range),
               match.numberOfRanges > 1,
               let numRange = Range(match.range(at: 1), in: stripped),
               let value = Double(stripped[numRange]) {
                return value
            }
        }
        return nil
    }
}

public struct MangaSeriesGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public var books: [MangaItem]

    public init(id: String, name: String, books: [MangaItem]) {
        self.id = id
        self.name = name
        self.books = books
    }

    public var representativeBook: MangaItem? { books.first }
    public var unreadCount: Int { books.filter(\.isUnread).count }
    public var completedCount: Int { books.filter(\.isCompleted).count }

    public var overallProgress: Double {
        guard !books.isEmpty else { return 0 }
        return books.reduce(0.0) { $0 + $1.progress } / Double(books.count)
    }

    public var latestActivityDate: Date {
        books.compactMap(\.lastReadDate).max() ?? books.map(\.dateAdded).max() ?? .distantPast
    }
}
