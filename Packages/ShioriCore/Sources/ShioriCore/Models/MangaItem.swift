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
    /// Optimization tier already applied to the local EPUB file (`nil` = original / unoptimized).
    public var optimizedQuality: DownloadQuality?

    public var currentPage: Int
    public var totalPages: Int
    public var isCompleted: Bool
    public var isFavorite: Bool
    public var lastReadDate: Date?
    public var dateAdded: Date

    public var preferredDirection: ReadingDirection?
    public var singleCoverOverride: Bool?
    public var spreadShiftOverride: Bool?
    /// Per-book spread (single/double/auto) override; `nil` follows the global `ReaderSettings.spreadMode`.
    public var preferredSpreadMode: SpreadMode?
    /// Per-book vertical-scroll (webtoon) override; `true` = vertical scroll, `false` = paged, `nil` = global `layoutMode`.
    public var preferredVerticalMode: Bool?
    /// Per-book margin-crop override; `nil` follows the global `ReaderSettings.marginCropEnabled`.
    public var preferredMarginCrop: Bool?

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
        optimizedQuality: DownloadQuality? = nil,
        currentPage: Int = 0,
        totalPages: Int = 0,
        isCompleted: Bool = false,
        isFavorite: Bool = false,
        lastReadDate: Date? = nil,
        dateAdded: Date = Date(),
        preferredDirection: ReadingDirection? = nil,
        singleCoverOverride: Bool? = nil,
        spreadShiftOverride: Bool? = nil,
        preferredSpreadMode: SpreadMode? = nil,
        preferredVerticalMode: Bool? = nil,
        preferredMarginCrop: Bool? = nil,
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
        self.optimizedQuality = optimizedQuality
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.isCompleted = isCompleted
        self.isFavorite = isFavorite
        self.lastReadDate = lastReadDate
        self.dateAdded = dateAdded
        self.preferredDirection = preferredDirection
        self.singleCoverOverride = singleCoverOverride
        self.spreadShiftOverride = spreadShiftOverride
        self.preferredSpreadMode = preferredSpreadMode
        self.preferredVerticalMode = preferredVerticalMode
        self.preferredMarginCrop = preferredMarginCrop
        self.shelfIds = shelfIds
        self.tags = tags
        self.genres = genres
        self.publicationYear = publicationYear
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, seriesName, volumeNumber, author, overview, source
        case jellyfinItemId, jellyfinParentId, primaryImageTag, serverURL
        case localFileName, fileExtension, fileSizeBytes, optimizedQuality
        case currentPage, totalPages, isCompleted, isFavorite, lastReadDate, dateAdded
        case preferredDirection, singleCoverOverride, spreadShiftOverride
        case preferredSpreadMode, preferredVerticalMode, preferredMarginCrop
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
        optimizedQuality = try c.decodeIfPresent(DownloadQuality.self, forKey: .optimizedQuality)
        currentPage = try c.decodeIfPresent(Int.self, forKey: .currentPage) ?? 0
        totalPages = try c.decodeIfPresent(Int.self, forKey: .totalPages) ?? 0
        isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        lastReadDate = try c.decodeIfPresent(Date.self, forKey: .lastReadDate)
        dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
        preferredDirection = try c.decodeIfPresent(ReadingDirection.self, forKey: .preferredDirection)
        singleCoverOverride = try c.decodeIfPresent(Bool.self, forKey: .singleCoverOverride)
        spreadShiftOverride = try c.decodeIfPresent(Bool.self, forKey: .spreadShiftOverride)
        preferredSpreadMode = try c.decodeIfPresent(SpreadMode.self, forKey: .preferredSpreadMode)
        preferredVerticalMode = try c.decodeIfPresent(Bool.self, forKey: .preferredVerticalMode)
        preferredMarginCrop = try c.decodeIfPresent(Bool.self, forKey: .preferredMarginCrop)
        shelfIds = try c.decodeIfPresent([String].self, forKey: .shelfIds) ?? []
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        publicationYear = try c.decodeIfPresent(Int.self, forKey: .publicationYear)
    }

    /// `true` when this book's local file has already been optimized (HEIC/resized).
    public var isOptimized: Bool {
        (optimizedQuality?.compressionRank ?? 0) > 0
    }

    /// `true` when optimizing this book at `target` would apply a strictly stronger compression tier.
    public func needsOptimization(for target: DownloadQuality) -> Bool {
        target != .original && (optimizedQuality?.compressionRank ?? 0) < target.compressionRank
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
            return Self.inferSeriesName(from: series)
        }
        return Self.inferSeriesName(from: title)
    }

    /// Clean list of individual author names (splits co-authors, strips parenthetical notes,
    /// normalizes NFD/full-width Latin, and rejects polluted book/magazine titles).
    public var normalizedAuthors: [String] {
        Self.parseAuthors(from: author, bookTitle: title)
    }

    /// Comma-joined cleaned author string for display, or `nil` when no valid author exists.
    public var displayAuthor: String? {
        let authors = normalizedAuthors
        return authors.isEmpty ? nil : authors.joined(separator: ", ")
    }

    // MARK: - Precompiled Regular Expressions (avoid per-call NSRegularExpression compilation across 1,000+ books)

    private static let episodeVolumeMarkerRegex = try! NSRegularExpression(pattern: #"第\s*\d+\s*[話巻]"#)
    private static let trailingParensRegex = try! NSRegularExpression(pattern: #"\s*[\(（][^)）]*[\)）]\s*$"#)
    private static let imprintRegex = try! NSRegularExpression(
        pattern: #"[\(（]([^)）]*(?:コミックス|コミック|BOOKS|文庫|新書|単行本|マガジン|ジャンプ|サンデー|チャンピオン|ヤング|電撃|角川|講談社|集英社|小学館|スクウェア|白泉社|秋田書店|芳文社|メディアワークス|将棋)[^)）]*)[\)）]\s*$"#,
        options: [.caseInsensitive]
    )
    private static let trailingSuffixRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\s*[-–—]?\s*\[[A-Z0-9]{6,}\]\s*$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s*【[^】]*】\s*$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(
            pattern: #"\s*[\(（][^)）]*(?:コミックス|コミック|BOOKS|文庫|新書|単行本|マガジン|ジャンプ|サンデー|チャンピオン|ヤング|電撃|角川|講談社|集英社|小学館|スクウェア|白泉社|秋田書店|芳文社|メディアワークス|Edition)[^)）]*[\)）]\s*$"#,
            options: [.caseInsensitive]
        )
    ]
    private static let leadingVolumePrefixRegex = try! NSRegularExpression(pattern: #"^(?:第\s*)?\d+\s*[集巻話]\s+"#)
    private static let seriesSuffixRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\s*[:：]\s*\d{1,3}$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s*(第\s*\d+\s*[巻話集]|\d+\s*[巻話集])$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s*(Vol\.?\s*\d+|v\d+|#\d+)$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s*[\(（\[]\s*\d+(?:\.\d+)?\s*[\)）\]]$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s+\d{1,3}$"#, options: [.caseInsensitive])
    ]
    private static let volumeNumberRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:第\s*|Vol\.?\s*|v|#)(\d+(?:\.\d+)?)\s*(?:巻|話|集)?$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*(?:巻|話|集)$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"[\(\[]\s*(\d+(?:\.\d+)?)\s*[\)\]]$"#, options: [.caseInsensitive]),
        try! NSRegularExpression(pattern: #"\s+(\d{1,3}(?:\.\d+)?)$"#, options: [.caseInsensitive])
    ]

    /// Converts full-width ASCII (`Ａ-Ｚ`, `ａ-ｚ`, `０-９`, full-width punctuation/space) to half-width
    /// while preserving Japanese kana/kanji untouched (unlike `.fullwidthToHalfwidth` which mangles katakana).
    private static func normalizeFullwidthASCII(_ input: String) -> String {
        var result = String()
        result.reserveCapacity(input.count)
        for scalar in input.precomposedStringWithCanonicalMapping.unicodeScalars {
            let v = scalar.value
            if v == 0x3000 {
                result.append(" ")
            } else if v >= 0xFF01 && v <= 0xFF5E, let ascii = UnicodeScalar(v - 0xFEE0) {
                result.unicodeScalars.append(ascii)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// Canonical key for comparing/merging author names across whitespace, NFD/NFC, case, and full-width ASCII variants.
    /// e.g. "土橋 真二郎" and "土橋真二郎" -> "土橋真二郎"; "て\u{3099}らうえあ" -> "でらうえあ".
    public static func authorGroupingKey(for raw: String) -> String {
        let normalized = normalizeFullwidthASCII(raw)
        let stripped = normalized.components(separatedBy: .whitespacesAndNewlines).joined()
        return stripped.lowercased()
    }

    /// Returns true if a string is obviously a generic folder, magazine issue, or non-author token.
    public static func isInvalidAuthorToken(_ raw: String) -> Bool {
        let normalized = normalizeFullwidthASCII(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { return true }
        let lower = normalized.lowercased()
        let ignored: Set<String> = [
            "books", "book", "manga", "comics", "comic", "media",
            "data", "library", "calibre", "kindle", "ebooks", "ebook", "novels",
            "kfx", "epub", "cbz", "cbr", "pdf", "zip", "mobi", "azw3",
            "著者不明", "作者不明", "unknown", "various", "anthology"
        ]
        if ignored.contains(lower) || lower.hasPrefix("ku_") || lower.hasPrefix("_") {
            return true
        }
        // Amazon ASIN folder names like "B08F1R4VWJ"
        if normalized.count == 10, normalized.hasPrefix("B0"),
           normalized.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            return true
        }
        // Magazine / issue / edition markers that belong to book titles, not authors
        let titleMarkers = ["月号", "[雑誌]", "【", "】", "complete版", "e-color", "vol.", "フルカラー"]
        if titleMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        if Self.episodeVolumeMarkerRegex.firstMatch(in: normalized, options: [], range: NSRange(normalized.startIndex..., in: normalized)) != nil {
            return true
        }
        return false
    }

    /// Parses and cleans raw author metadata into individual normalized author names.
    public static func parseAuthors(from raw: String?, bookTitle: String? = nil) -> [String] {
        guard let raw else { return [] }
        let nfc = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nfc.isEmpty else { return [] }
        if isInvalidAuthorToken(nfc) { return [] }

        // Reject values that are actually the book's own title or series folder name
        if let bookTitle, !bookTitle.isEmpty {
            let rawKey = authorGroupingKey(for: stripPublisherSuffixes(from: nfc))
            let titleKey = authorGroupingKey(for: stripPublisherSuffixes(from: bookTitle))
            let seriesKey = authorGroupingKey(for: inferSeriesName(from: bookTitle))
            if !rawKey.isEmpty {
                if rawKey == titleKey || rawKey == seriesKey {
                    return []
                }
                if rawKey.count >= 8 && (titleKey.hasPrefix(rawKey) || rawKey.hasPrefix(titleKey)) {
                    return []
                }
            }
        }

        // Split co-authors on comma, Japanese comma, plus, or slash (preserving "・" used in Western names)
        let separators = CharacterSet(charactersIn: ",、，+＋/／")
        let parts = nfc.components(separatedBy: separators)

        var seenKeys = Set<String>()
        var results: [String] = []
        for part in parts {
            var cleaned = normalizeFullwidthASCII(part)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Strip trailing parenthetical publisher/role notes e.g. "三秋縋（メディアワークス文庫「三日間の幸福」）"
            let range = NSRange(cleaned.startIndex..., in: cleaned)
            let stripped = Self.trailingParensRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                cleaned = stripped
            }
            // Collapse internal consecutive spaces to a single space
            cleaned = cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")

            guard !cleaned.isEmpty, cleaned.count <= 28, !isInvalidAuthorToken(cleaned) else {
                continue
            }
            let key = authorGroupingKey(for: cleaned)
            if !key.isEmpty && seenKeys.insert(key).inserted {
                results.append(cleaned)
            }
        }
        return results
    }

    /// Extracts publisher/imprint label from trailing parentheses when Jellyfin genres are absent
    /// e.g. "ゆるキャン△ １巻 (まんがタイムKRコミックス)" -> "まんがタイムKRコミックス"
    public var inferredImprint: String? {
        let range = NSRange(title.startIndex..., in: title)
        guard let match = Self.imprintRegex.firstMatch(in: title, options: [], range: range),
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
        var changed = true
        while changed {
            changed = false
            for regex in trailingSuffixRegexes {
                let range = NSRange(s.startIndex..., in: s)
                let replaced = regex.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !replaced.isEmpty && replaced.count < s.count {
                    s = replaced
                    changed = true
                }
            }
        }
        // Collapse full-width spaces and repeated spaces into a single half-width space for clean UI display
        s = s.replacingOccurrences(of: "\u{3000}", with: " ")
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
        return s
    }

    private static func normalizeDigits(_ string: String) -> String {
        normalizeFullwidthASCII(string)
    }

    public static func inferSeriesName(from title: String) -> String {
        var cleaned = stripPublisherSuffixes(from: title)
        // Strip leading volume prefix like "2集 優し異世界へようこそ" or "10集 優し異世界へようこそ"
        let normLeading = normalizeDigits(cleaned)
        if let match = leadingVolumePrefixRegex.firstMatch(in: normLeading, options: [], range: NSRange(normLeading.startIndex..., in: normLeading)),
           let swiftRange = Range(match.range, in: normLeading) {
            let prefixLen = normLeading.distance(from: normLeading.startIndex, to: swiftRange.upperBound)
            if prefixLen > 0, prefixLen < cleaned.count {
                let cutIndex = cleaned.index(cleaned.startIndex, offsetBy: prefixLen)
                let remainder = String(cleaned[cutIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !remainder.isEmpty {
                    cleaned = remainder
                }
            }
        }

        let normalized = normalizeDigits(cleaned)
        for regex in seriesSuffixRegexes {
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
        return cleaned
    }

    public static func inferVolumeNumber(from title: String) -> Double? {
        let stripped = normalizeDigits(stripPublisherSuffixes(from: title))
        for regex in volumeNumberRegexes {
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

    /// Stable book IDs of this group. Snapshot `books` copies may carry stale reading progress;
    /// resolve live values with `LibraryStore.book(id:)` / `CatalogStore.book(id:)` before opening a reader.
    public var bookIds: [String] { books.map(\.id) }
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
