import Foundation

extension MangaItem {
    // MARK: - Precompiled Regular Expressions (avoid per-call NSRegularExpression compilation across 1,000+ books)

    private static let episodeVolumeMarkerRegex = NSRegularExpression.literal(pattern: #"第\s*\d+\s*[話巻]"#)
    private static let trailingParensRegex = NSRegularExpression.literal(pattern: #"\s*[\(（][^)）]*[\)）]\s*$"#)
    private static let imprintKeywords = [
        "コミックス", "コミック", "BOOKS", "文庫", "新書", "単行本", "マガジン", "ジャンプ", "サンデー", "チャンピオン",
        "ヤング", "電撃", "角川", "講談社", "集英社", "小学館", "スクウェア", "白泉社", "秋田書店", "芳文社", "メディアワークス",
    ].joined(separator: "|")
    private static let imprintRegex = NSRegularExpression.literal(
        pattern: #"[\(（]([^)）]*(?:"# + imprintKeywords + #"|将棋)[^)）]*)[\)）]\s*$"#,
        options: [.caseInsensitive],
    )
    private static let trailingSuffixRegexes: [NSRegularExpression] = [
        NSRegularExpression.literal(pattern: #"\s*[-–—]?\s*\[[A-Z0-9]{6,}\]\s*$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s*【[^】]*】\s*$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(
            pattern: #"\s*[\(（][^)）]*(?:"# + imprintKeywords + #"|Edition)[^)）]*[\)）]\s*$"#,
            options: [.caseInsensitive],
        ),
    ]
    private static let leadingVolumePrefixRegex = NSRegularExpression.literal(pattern: #"^(?:第\s*)?\d+\s*[集巻話]\s+"#)
    private static let seriesSuffixRegexes: [NSRegularExpression] = [
        NSRegularExpression.literal(pattern: #"\s*[:：]\s*\d{1,3}$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s*(第\s*\d+\s*[巻話集]|\d+\s*[巻話集])$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s*(Vol\.?\s*\d+|v\d+|#\d+)$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s*[\(（\[]\s*\d+(?:\.\d+)?\s*[\)）\]]$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s+\d{1,3}$"#, options: [.caseInsensitive]),
    ]
    private static let volumeNumberRegexes: [NSRegularExpression] = [
        NSRegularExpression.literal(
            pattern: #"(?:第\s*|Vol\.?\s*|v|#)(\d+(?:\.\d+)?)\s*(?:巻|話|集)?$"#,
            options: [.caseInsensitive],
        ),
        NSRegularExpression.literal(pattern: #"(\d+(?:\.\d+)?)\s*(?:巻|話|集)$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"[\(\[]\s*(\d+(?:\.\d+)?)\s*[\)\]]$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s+(\d{1,3}(?:\.\d+)?)$"#, options: [.caseInsensitive]),
    ]

    /// Converts full-width ASCII (`Ａ-Ｚ`, `ａ-ｚ`, `０-９`, full-width punctuation/space) to half-width
    /// while preserving Japanese kana/kanji untouched (unlike `.fullwidthToHalfwidth` which mangles katakana).
    private static func normalizeFullwidthASCII(_ input: String) -> String {
        var result = String()
        result.reserveCapacity(input.count)
        for scalar in input.precomposedStringWithCanonicalMapping.unicodeScalars {
            let value = scalar.value
            if value == 0x3000 {
                result.append(" ")
            } else if value >= 0xFF01 && value <= 0xFF5E, let ascii = UnicodeScalar(value - 0xFEE0) {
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
        let ignored: Set = [
            "books", "book", "manga", "comics", "comic", "media",
            "data", "library", "calibre", "kindle", "ebooks", "ebook", "novels",
            "kfx", "epub", "cbz", "cbr", "pdf", "zip", "mobi", "azw3",
            "著者不明", "作者不明", "unknown", "various", "anthology",
        ]
        if ignored.contains(lower) || lower.hasPrefix("ku_") || lower.hasPrefix("_") {
            return true
        }
        // Amazon ASIN folder names like "B08F1R4VWJ"
        if normalized.count == 10, normalized.hasPrefix("B0"),
           normalized.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) })
        {
            return true
        }
        // Magazine / issue / edition markers that belong to book titles, not authors
        let titleMarkers = ["月号", "[雑誌]", "【", "】", "complete版", "e-color", "vol.", "フルカラー"]
        if titleMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        if Self.episodeVolumeMarkerRegex.firstMatch(
            in: normalized,
            options: [],
            range: NSRange(normalized.startIndex..., in: normalized),
        ) != nil {
            return true
        }
        return false
    }

    // swiftlint:disable cyclomatic_complexity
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
            let stripped = Self.trailingParensRegex.stringByReplacingMatches(
                in: cleaned,
                options: [],
                range: range,
                withTemplate: "",
            )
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

    // swiftlint:enable cyclomatic_complexity

    /// Extracts publisher/imprint label from trailing parentheses when Jellyfin genres are absent
    /// e.g. "ゆるキャン△ １巻 (まんがタイムKRコミックス)" -> "まんがタイムKRコミックス"
    public var inferredImprint: String? {
        let range = NSRange(title.startIndex..., in: title)
        guard let match = Self.imprintRegex.firstMatch(in: title, options: [], range: range),
              match.numberOfRanges > 1,
              let innerRange = Range(match.range(at: 1), in: title)
        else {
            return nil
        }
        let value = String(title[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Normalizes full-width digits/spaces and strips trailing Japanese publisher/ASIN labels
    /// e.g. "あいうら(1) (角川コミックス・エース・エクストラ)" -> series "あいうら", volume 1
    /// e.g. "１Ｆの騎士　１巻 (ＦＵＺコミックス)" -> series "１Ｆの騎士", volume 1
    public static func stripPublisherSuffixes(from title: String) -> String {
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove trailing [B09MQ7YQZ2] or (Japanese Edition) or (○○コミックス...) labels
        var changed = true
        while changed {
            changed = false
            for regex in trailingSuffixRegexes {
                let range = NSRange(name.startIndex..., in: name)
                let replaced = regex.stringByReplacingMatches(in: name, options: [], range: range, withTemplate: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !replaced.isEmpty && replaced.count < name.count {
                    name = replaced
                    changed = true
                }
            }
        }
        // Collapse full-width spaces and repeated spaces into a single half-width space for clean UI display
        name = name.replacingOccurrences(of: "\u{3000}", with: " ")
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
        return name
    }

    private static func normalizeDigits(_ string: String) -> String {
        normalizeFullwidthASCII(string)
    }

    public static func inferSeriesName(from title: String) -> String {
        var cleaned = stripPublisherSuffixes(from: title)
        // Strip leading volume prefix like "2集 優し異世界へようこそ" or "10集 優し異世界へようこそ"
        let normLeading = normalizeDigits(cleaned)
        if let match = leadingVolumePrefixRegex.firstMatch(
               in: normLeading,
               options: [],
               range: NSRange(normLeading.startIndex..., in: normLeading),
           ),
           let swiftRange = Range(match.range, in: normLeading)
        {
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
               let swiftRange = Range(match.range, in: normalized)
            {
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
               let value = Double(stripped[numRange])
            {
                return value
            }
        }
        return nil
    }
}
