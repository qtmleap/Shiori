import Foundation
import ShioriCore

/// The normalized text of one chapter and the ruby annotations that are safe to attach to it.
///
/// Shared by the CoreText paginator and the HTML renderer, so both reject exactly the same annotations.
struct TextChapterContent: Equatable, Sendable {
    /// Heading and separator (when present) followed by the normalized body.
    let text: String
    /// UTF-16 length of the heading plus its separator; `0` without a heading.
    let headingLengthUTF16: Int
    /// Sorted, non-overlapping, in-bounds UTF-16 ranges into `text`.
    let rubyAnnotations: [EPUBRubyAnnotation]

    init(text: String, headingLengthUTF16: Int = 0, rubyAnnotations: [EPUBRubyAnnotation] = []) {
        self.text = text
        self.headingLengthUTF16 = headingLengthUTF16
        self.rubyAnnotations = rubyAnnotations
    }

    /// `rubyAnnotations` are offsets into the raw `body`.
    init(title: String?, body: String, rubyAnnotations: [EPUBRubyAnnotation] = []) {
        let heading = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized = Self.normalize(body, rubyAnnotations: rubyAnnotations)
        let separator = heading.isEmpty || normalized.body.isEmpty ? "" : "\n"
        let offset = heading.utf16.count + separator.utf16.count
        text = heading + separator + normalized.body
        headingLengthUTF16 = offset
        self.rubyAnnotations = normalized.rubyAnnotations.map {
            EPUBRubyAnnotation(location: $0.location + offset, length: $0.length, reading: $0.reading)
        }
    }

    /// Unifies line breaks, drops trailing blank lines (they would only add empty pages) and keeps the annotations
    /// that still describe a valid range of the result.
    static func normalize(
        _ body: String, rubyAnnotations: [EPUBRubyAnnotation],
    ) -> (body: String, rubyAnnotations: [EPUBRubyAnnotation]) {
        // UTF-16 offsets of every `\r` that `\r\n` -> `\n` removes, in ascending order.
        var removed: [Int] = []
        if !rubyAnnotations.isEmpty, body.utf8.contains(13) {
            var previousWasReturn = false
            for (offset, unit) in body.utf16.enumerated() {
                if previousWasReturn, unit == 10 {
                    removed.append(offset - 1)
                }
                previousWasReturn = unit == 13
            }
        }
        var content = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        while content.last?.isWhitespace == true {
            content.removeLast()
        }
        guard !rubyAnnotations.isEmpty else { return (content, []) }
        let mapped = rubyAnnotations.compactMap { ruby -> EPUBRubyAnnotation? in
            let (end, overflow) = ruby.location.addingReportingOverflow(ruby.length)
            guard !overflow, ruby.location >= 0, ruby.length > 0 else { return nil }
            let start = ruby.location - count(of: removed, below: ruby.location)
            let length = end - count(of: removed, below: end) - start
            return EPUBRubyAnnotation(location: start, length: length, reading: ruby.reading)
        }
        return (content, validated(mapped, in: content))
    }

    /// Drops empty, out-of-bounds, overlapping and multi-line ranges and ranges that split a composed character.
    static func validated(_ annotations: [EPUBRubyAnnotation], in text: String) -> [EPUBRubyAnnotation] {
        let string = text as NSString
        let length = string.length
        var result: [EPUBRubyAnnotation] = []
        var previousEnd = 0
        for ruby in annotations.sorted(by: { $0.location < $1.location }) {
            let (end, overflow) = ruby.location.addingReportingOverflow(ruby.length)
            guard !ruby.reading.isEmpty, !overflow, ruby.location >= previousEnd, ruby.length > 0, end <= length
            else { continue }
            let range = NSRange(location: ruby.location, length: ruby.length)
            guard string.rangeOfComposedCharacterSequences(for: range) == range,
                  string.rangeOfCharacter(from: .newlines, options: [], range: range).location == NSNotFound
            else { continue }
            result.append(ruby)
            previousEnd = end
        }
        return result
    }

    private static func count(of sorted: [Int], below value: Int) -> Int {
        var low = 0
        var high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < value {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}
