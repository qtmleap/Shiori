import Foundation

extension MangaItem {
    // MARK: - Precompiled Regular Expressions (avoid per-call NSRegularExpression compilation across 1,000+ books)

    private static let episodeVolumeMarkerRegex = NSRegularExpression.literal(pattern: #"第\s*\d+\s*[話巻]"#)
    private static let trailingParensRegex = NSRegularExpression.literal(pattern: #"\s*[\(（][^)）]*[\)）]\s*$"#)
    private static let imprintKeywords = [
        "コミックス", "コミック", "BOOKS", "文庫", "新書", "単行本", "マガジン", "ジャンプ", "サンデー", "チャンピオン",
        "ヤング", "電撃", "角川", "講談社", "集英社", "小学館", "スクウェア", "白泉社", "秋田書店", "芳文社", "メディアワークス",
        "COMICS", "ＣＯＭＩＣＳ",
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
        NSRegularExpression.literal(
            pattern: #"\s*(?:第\s*)?\d+(?:\.\d+)?\s*[巻話集]$"#,
            options: [.caseInsensitive],
        ),
        NSRegularExpression.literal(
            pattern: #"\s*(?:Vol(?:ume|\.)?\s*|v|#)\d+(?:\.\d+)?$"#,
            options: [.caseInsensitive],
        ),
        NSRegularExpression.literal(pattern: #"\s*[\(（\[]\s*\d+(?:\.\d+)?\s*[\)）\]]$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s+\d{1,3}(?:\.\d+)?$"#, options: [.caseInsensitive]),
    ]
    private static let volumeNumberRegexes: [NSRegularExpression] = [
        NSRegularExpression.literal(
            pattern: #"(?:第\s*|Vol(?:ume|\.)?\s*|v|#)(\d+(?:\.\d+)?)\s*(?:巻|話|集)?$"#,
            options: [.caseInsensitive],
        ),
        NSRegularExpression.literal(pattern: #"(\d+(?:\.\d+)?)\s*(?:巻|話|集)$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"[\(\[]\s*(\d+(?:\.\d+)?)\s*[\)\]]$"#, options: [.caseInsensitive]),
        NSRegularExpression.literal(pattern: #"\s+(\d{1,3}(?:\.\d+)?)$"#, options: [.caseInsensitive]),
    ]

    /// A trailing publication year (`(2003)`, `(2003-2005)`) or release tag (`(Digital)`), along with the release group and
    /// other notes behind it. A number in parentheses is no note but the volume.
    private static let releaseTagRegex = NSRegularExpression.literal(
        pattern: #"\s*[\(\[]\s*(?:(?:19|20)\d{2}(?:\s*-\s*(?:19|20)\d{2})?"#
            + #"|(?:official\s+)?(?:digital|web|scans?)(?:[\s-]*(?:hd|rip|dl|release|version|scans?))?)\s*[\)\]]"#
            + #"(?:\s*[\(\[](?!\s*\d+(?:\.\d+)?\s*[\)\]])[^\)\]]*[\)\]])*\s*$"#,
        options: [.caseInsensitive],
    )
    /// What is left between the series and the volume once the volume is cut off. A dash belongs to the name when it
    /// directly follows it, as in `Fate -Zero-`.
    private static let danglingSeparatorRegex = NSRegularExpression.literal(pattern: #"(?:\s*[,、:]|\s+[-–—])+\s*$"#)

    /// An edition behind the volume, with what comes with it: `特装版`, `(小冊子付き限定版)`. Needs a space, unless it directly
    /// follows the volume as in `3巻特装版`.
    private static let editionRegex = NSRegularExpression.literal(
        pattern: #"(?:\s+\(?(?![上中下]巻)[^\s\d()]*?|(?<=[\d巻話集)])\(?[^\s\d()巻話集]*?)(?:特装|限定|新装|完全)版\s*\)?$"#,
    )
    /// `上`, `中` or `下`. Without parentheses or `巻` it needs a space in front, because names end in these characters too.
    private static let volumePartRegex = NSRegularExpression.literal(
        pattern: #"(?:\s+[上中下]|\s*\(\s*[上中下]巻?\s*\)|\s*[上中下]巻)$"#,
    )
    /// `c001-010`, `Ch. 1-10`
    private static let chapterRangeRegex = NSRegularExpression.literal(
        pattern: #"\s+(?:c|(?:ch|chap|chapters?)\.?\s*)(\d+(?:\.\d+)?)\s*[-–—~〜]\s*c?\d+(?:\.\d+)?$"#,
        options: [.caseInsensitive],
    )

    /// Converts full-width ASCII (`Ａ-Ｚ`, `ａ-ｚ`, `０-９`, full-width punctuation/space) to half-width
    /// while preserving Japanese kana/kanji untouched (unlike `.fullwidthToHalfwidth` which mangles katakana).
    static func normalizeFullwidthASCII(_ input: String) -> String {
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
        if normalized.isEmpty {
            return true
        }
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
        if isInvalidAuthorToken(nfc) {
            return []
        }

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

    /// Removes what `regex` finds at the end of `name`, unless nothing would be left. The pattern is applied to the
    /// half-width form, but the characters that stay are the original ones.
    private static func removingSuffix(_ regex: NSRegularExpression, from name: String) -> String? {
        let normalized = normalizeFullwidthASCII(name)
        guard let match = regex.firstMatch(in: normalized, options: [], range: NSRange(normalized.startIndex..., in: normalized)),
              let range = Range(match.range, in: normalized) else { return nil }
        let length = normalized.distance(from: normalized.startIndex, to: range.lowerBound)
        let remainder = String(name.prefix(length)).trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? nil : remainder
    }

    /// `stripPublisherSuffixes(from:)`, and also years and release tags, which only `displayTitle` keeps.
    private static func strippingAllLabels(from title: String) -> String {
        var name = stripPublisherSuffixes(from: title)
        while let shorter = removingSuffix(releaseTagRegex, from: name) {
            name = stripPublisherSuffixes(from: shorter)
        }
        return name
    }

    /// A number between 1900 and 2099 is a publication year, never a volume.
    static func isPublicationYear(_ number: Double) -> Bool {
        (1900 ... 2099).contains(number)
    }

    private static func strippingLeadingVolume(from title: String) -> String {
        let normalized = normalizeFullwidthASCII(title)
        let range = NSRange(normalized.startIndex..., in: normalized)
        guard let match = leadingVolumePrefixRegex.firstMatch(in: normalized, options: [], range: range),
              let prefix = Range(match.range, in: normalized) else { return title }
        let length = normalized.distance(from: normalized.startIndex, to: prefix.upperBound)
        let remainder = title.dropFirst(length).trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? title : remainder
    }

    /// e.g. "Berserk v01 (2003) (Digital)" -> "Berserk"; "作品【単話】（１） (FEEL COMICS)" -> "作品"
    public static func inferSeriesName(from title: String) -> String {
        let name = strippingLeadingVolume(from: splittingVolumePart(of: title).name)
        // The volume may still be a year, as in "Title #2021".
        let hasVolume = trailingNumber(of: name).map { !isPublicationYear($0) } ?? true
        guard hasVolume, let series = seriesSuffixRegexes.lazy.compactMap({ removingSuffix($0, from: name) }).first else {
            return name
        }
        // Labels in front of the volume come to light only now.
        return strippingAllLabels(from: removingSuffix(danglingSeparatorRegex, from: series) ?? series)
    }

    public static func inferVolumeNumber(from title: String) -> Double? {
        let (name, part) = splittingVolumePart(of: title)
        return volumeNumber(of: name) ?? part
    }

    private static func volumeNumber(of name: String) -> Double? {
        trailingNumber(of: name).flatMap { isPublicationYear($0) ? nil : $0 }
    }

    /// `title` without labels, edition and a trailing `上` / `中` / `下` or chapter range, and the number the latter stands
    /// for. A numbered volume in front of it, as in `Akira v03 c020-030`, stays in `name` and is the actual volume.
    private static func splittingVolumePart(of title: String) -> (name: String, part: Double?) {
        let name = strippingEdition(from: strippingAllLabels(from: title))
        guard let (rest, part) = trailingPart(of: name) else { return (name, nil) }
        return (strippingAllLabels(from: removingSuffix(danglingSeparatorRegex, from: rest) ?? rest), part)
    }

    /// Only behind a volume: otherwise the edition tells two series apart, as in `AKIRA 完全版`.
    private static func strippingEdition(from name: String) -> String {
        guard let shorter = removingSuffix(editionRegex, from: name) else { return name }
        let rest = strippingAllLabels(from: shorter)
        return volumeNumber(of: rest) != nil || trailingPart(of: rest) != nil ? rest : name
    }

    private static func trailingPart(of name: String) -> (rest: String, number: Double)? {
        if let rest = removingSuffix(volumePartRegex, from: name) {
            let numbers: [Character: Double] = ["上": 1, "中": 2, "下": 3]
            return name.reversed().lazy.compactMap { numbers[$0] }.first.map { (rest, $0) }
        }
        guard let rest = removingSuffix(chapterRangeRegex, from: name),
              let start = firstNumber(in: name, matching: chapterRangeRegex) else { return nil }
        return (rest, start)
    }

    private static func trailingNumber(of name: String) -> Double? {
        volumeNumberRegexes.lazy.compactMap { firstNumber(in: name, matching: $0) }.first
    }

    /// The number in the first capture group of `regex`.
    private static func firstNumber(in name: String, matching regex: NSRegularExpression) -> Double? {
        let normalized = normalizeFullwidthASCII(name)
        guard let match = regex.firstMatch(in: normalized, options: [], range: NSRange(normalized.startIndex..., in: normalized)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: normalized) else { return nil }
        return Double(normalized[range])
    }
}
