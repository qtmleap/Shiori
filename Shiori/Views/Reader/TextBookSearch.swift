import Foundation
import ShioriCore

/// One occurrence of a query in the text of a book.
struct TextSearchMatch: Identifiable, Hashable, Sendable {
    struct Position: Hashable, Sendable {
        let chapterIndex: Int
        let matchOffset: Int
    }

    /// Book page of the chapter.
    let chapterIndex: Int
    let chapterTitle: String?
    /// UTF-16 offset in `TextChapterContent.text`, the text the paginator lays out.
    let matchOffset: Int
    /// Position of the match in its chapter (`0 ... 1`), on the same scale as `TextChapterLayout.progress`.
    let chapterProgress: Double
    /// The text around the match, on one line.
    let snippetPrefix: String
    let matchedText: String
    let snippetSuffix: String

    var id: Position {
        Position(chapterIndex: chapterIndex, matchOffset: matchOffset)
    }

    var snippet: String {
        snippetPrefix + matchedText + snippetSuffix
    }
}

struct TextSearchResult: Equatable, Sendable {
    var matches: [TextSearchMatch] = []
    /// The search stopped at its limit, so there may be more matches.
    var isTruncated = false

    /// Matches of one chapter, in reading order.
    struct ChapterGroup: Identifiable, Equatable, Sendable {
        let chapterIndex: Int
        let chapterTitle: String?
        var matches: [TextSearchMatch]

        var id: Int {
            chapterIndex
        }
    }

    var chapterGroups: [ChapterGroup] {
        var groups: [ChapterGroup] = []
        for match in matches {
            if groups.last?.chapterIndex == match.chapterIndex {
                groups[groups.count - 1].matches.append(match)
            } else {
                groups.append(ChapterGroup(
                    chapterIndex: match.chapterIndex, chapterTitle: match.chapterTitle, matches: [match],
                ))
            }
        }
        return groups
    }
}

/// Full-text search over the text chapters of one book.
///
/// Chapters are normalized once, exactly as for pagination, so a match offset is a page position. Case and full- or
/// half-width forms are ignored. Kana marks are not: か and が are different letters.
struct TextBookSearch: Sendable {
    struct Chapter: Sendable {
        let index: Int
        let title: String?
        let text: String

        init(index: Int, title: String?, content: TextChapterContent) {
            self.index = index
            self.title = title
            text = content.text
        }
    }

    /// A one-letter query can match tens of thousands of times; nobody scrolls through that.
    static let defaultLimit = 1000
    static let contextBefore = 16
    static let contextAfter = 48

    let chapters: [Chapter]

    init(chapters: [Chapter]) {
        self.chapters = chapters
    }

    /// Copies the text of the whole book: create it off the main thread.
    init(document: EPUBDocument) {
        chapters = document.pages.enumerated().compactMap { index, page in
            guard case let .text(title, body, _) = page.content else { return nil }
            let heading = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Chapter(
                index: index,
                title: heading.isEmpty ? document.chapterTitle(forPage: index) : heading,
                content: TextChapterContent(title: title, body: body),
            )
        }
    }

    /// Matches in reading order. A cancelled task gets what was found so far.
    func search(_ query: String, limit: Int = Self.defaultLimit) -> TextSearchResult {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = TextSearchResult()
        guard !needle.isEmpty, limit > 0 else { return result }
        for chapter in chapters {
            guard !Task.isCancelled else { break }
            append(matchesOf: needle, in: chapter, limit: limit, to: &result)
            if result.isTruncated {
                break
            }
        }
        return result
    }

    private func append(matchesOf needle: String, in chapter: Chapter, limit: Int, to result: inout TextSearchResult) {
        let text = chapter.text as NSString
        let length = text.length
        var location = 0
        while location < length, !Task.isCancelled {
            let found = text.range(
                of: needle,
                options: [.caseInsensitive, .widthInsensitive],
                range: NSRange(location: location, length: length - location),
            )
            guard found.location != NSNotFound, found.length > 0 else { return }
            guard result.matches.count < limit else {
                result.isTruncated = true
                return
            }
            result.matches.append(Self.match(at: found, in: text, chapter: chapter))
            location = NSMaxRange(found)
        }
    }

    private static func match(at range: NSRange, in text: NSString, chapter: Chapter) -> TextSearchMatch {
        let end = NSMaxRange(range)
        let start = max(range.location - contextBefore, 0)
        let limit = min(end + contextAfter, text.length)
        // Never cuts an emoji or a combined character in half.
        let context = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: limit - start))
        let before = text.substring(with: NSRange(location: context.location, length: range.location - context.location))
        let after = text.substring(with: NSRange(location: end, length: NSMaxRange(context) - end))
        let prefix = String(singleLine(before).drop(while: \.isWhitespace))
        var suffix = singleLine(after)
        while suffix.last?.isWhitespace == true {
            suffix.removeLast()
        }
        return TextSearchMatch(
            chapterIndex: chapter.index,
            chapterTitle: chapter.title,
            matchOffset: range.location,
            chapterProgress: Double(range.location) / Double(text.length),
            snippetPrefix: (context.location > 0 ? "…" : "") + prefix,
            matchedText: singleLine(text.substring(with: range)),
            snippetSuffix: suffix + (NSMaxRange(context) < text.length ? "…" : ""),
        )
    }

    /// Every run of spaces and line breaks becomes one space.
    private static func singleLine(_ text: String) -> String {
        var result = ""
        for character in text {
            guard character.isWhitespace else {
                result.append(character)
                continue
            }
            if result.last != " " {
                result.append(" ")
            }
        }
        return result
    }
}
