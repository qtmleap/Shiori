import Foundation

/// Accumulates reflowable XHTML prose into plain text lines.
///
/// - Runs of ASCII whitespace collapse to a single space (HTML semantics); U+3000 indentation is preserved.
/// - A source line break between CJK characters is dropped instead of becoming a space.
/// - `<br>` always ends a line (an empty `<p><br/></p>` yields a blank line); block boundaries end non-blank lines.
struct XHTMLTextBuilder {
    /// A place in the text collected so far.
    struct Position: Equatable {
        let line: Int
        let utf16Offset: Int
    }

    private struct Line {
        var text = ""
        var utf16Length = 0
        /// Relative to the start of the line.
        var rubies: [EPUBRubyAnnotation] = []

        var isBlank: Bool {
            text.allSatisfy(XHTMLTextBuilder.isBlankCharacter)
        }

        mutating func append(_ char: Character) {
            text.append(char)
            utf16Length += char.utf16.count
        }
    }

    private var lines: [Line] = []
    private var current = Line()

    /// `true` while nothing but whitespace has been collected.
    var isEmpty: Bool {
        current.isBlank && lines.allSatisfy(\.isBlank)
    }

    /// `true` when the line being built already holds visible text.
    var currentLineHasText: Bool {
        !current.isBlank
    }

    var position: Position {
        Position(line: lines.count, utf16Offset: current.utf16Length)
    }

    /// Puts `reading` over the text between two positions of the line being built, without surrounding whitespace.
    /// Bases broken over several lines keep their text but lose the reading.
    mutating func annotate(from start: Position, to end: Position, reading: String) {
        guard start.line == lines.count, end.line == lines.count, start.utf16Offset < end.utf16Offset, !reading.isEmpty
        else { return }
        let text = current.text
        var base = text[String.Index(utf16Offset: start.utf16Offset, in: text) ..< String.Index(
            utf16Offset: end.utf16Offset,
            in: text,
        )]
        while let first = base.first, Self.isBlankCharacter(first) {
            base.removeFirst()
        }
        while let last = base.last, Self.isBlankCharacter(last) {
            base.removeLast()
        }
        guard !base.isEmpty else { return }
        let location = base.startIndex.utf16Offset(in: text)
        current.rubies.append(EPUBRubyAnnotation(
            location: location,
            length: base.endIndex.utf16Offset(in: text) - location,
            reading: reading,
        ))
    }

    mutating func appendText(_ raw: String, preserveWhitespace: Bool) {
        if preserveWhitespace {
            let pieces = raw.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if index > 0 {
                    endLine(trimming: false)
                }
                piece.forEach { current.append($0) }
            }
            return
        }
        var pendingSpace = false
        var pendingNewline = false
        for char in raw {
            if Self.isCollapsibleWhitespace(char) {
                pendingSpace = true
                if Self.isSourceNewline(char) {
                    pendingNewline = true
                }
                continue
            }
            if pendingSpace {
                emitCollapsedSpace(before: char, containsNewline: pendingNewline)
                pendingSpace = false
                pendingNewline = false
            }
            current.append(char)
        }
        if pendingSpace {
            emitCollapsedSpace(before: nil, containsNewline: pendingNewline)
        }
    }

    /// `<br>`: always ends the current line, even when it is empty.
    mutating func lineBreak() {
        endLine(trimming: true)
    }

    /// Block boundary: ends the current line only when it holds visible text.
    mutating func blockBreak() {
        if currentLineHasText {
            endLine(trimming: true)
        } else {
            current = Line()
        }
    }

    private mutating func endLine(trimming: Bool) {
        if trimming {
            current.text = Self.trimTrailingASCII(current.text)
        }
        lines.append(current)
        current = Line()
    }

    /// Joined body text without leading/trailing blank lines; long blank runs are capped at two lines.
    /// Ruby offsets refer to the joined text.
    func finish() -> (body: String, rubyAnnotations: [EPUBRubyAnnotation]) {
        var all = lines
        if currentLineHasText {
            var last = current
            last.text = Self.trimTrailingASCII(last.text)
            all.append(last)
        }
        var result: [String] = []
        var rubies: [EPUBRubyAnnotation] = []
        var offset = 0
        var blankRun = 0
        for line in all {
            if line.isBlank {
                if result.isEmpty {
                    continue
                }
                blankRun += 1
                if blankRun > 2 {
                    continue
                }
                result.append("")
                offset += 1
            } else {
                blankRun = 0
                result.append(line.text)
                rubies += line.rubies.map {
                    EPUBRubyAnnotation(location: offset + $0.location, length: $0.length, reading: $0.reading)
                }
                offset += line.text.utf16.count + 1
            }
        }
        while let last = result.last, last.isEmpty {
            result.removeLast()
        }
        let body = result.joined(separator: "\n")
        return (body, EPUBRubyAnnotation.validated(rubies, in: body))
    }

    private mutating func emitCollapsedSpace(before next: Character?, containsNewline: Bool) {
        guard let previous = current.text.last, previous != " " else { return }
        if containsNewline, Self.isCJK(previous) || next.map(Self.isCJK) == true {
            return
        }
        current.append(" ")
    }

    // MARK: Character classes

    /// CRLF is a single `Character`, different from both CR and LF.
    private static func isSourceNewline(_ char: Character) -> Bool {
        char == "\n" || char == "\r" || char == "\r\n"
    }

    static func isCollapsibleWhitespace(_ char: Character) -> Bool {
        char == " " || char == "\t" || char == "\u{000C}" || isSourceNewline(char)
    }

    /// Whitespace that carries no visible content (incl. NBSP, ideographic space and zero-width characters).
    static func isBlankCharacter(_ char: Character) -> Bool {
        if char.isWhitespace {
            return true
        }
        return char == "\u{200B}" || char == "\u{FEFF}" || char == "\u{2060}"
    }

    static func isCJK(_ char: Character) -> Bool {
        guard let value = char.unicodeScalars.first?.value else { return false }
        return (0x2E80 ..< 0xA000).contains(value) || (0xAC00 ..< 0xD7B0).contains(value) ||
            (0xF900 ..< 0xFB00).contains(value) || (0xFF00 ..< 0xFFF0).contains(value)
    }

    /// Trims trailing ASCII whitespace only. Leading ASCII spaces only survive inside `<pre>` (collapsed elsewhere),
    /// and U+3000 paragraph indentation is never touched.
    static func trimTrailingASCII(_ text: String) -> String {
        var slice = Substring(text)
        while let last = slice.last, isCollapsibleWhitespace(last) {
            slice.removeLast()
        }
        return String(slice)
    }
}
