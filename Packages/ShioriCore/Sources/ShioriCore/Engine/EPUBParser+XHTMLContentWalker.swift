import Foundation
import SwiftSoup

/// One reading-order unit extracted from a spine XHTML document.
enum XHTMLContentSegment: Equatable {
    case text(title: String?, body: String, rubyAnnotations: [EPUBRubyAnnotation] = [])
    case image(archivePath: String)
}

/// Single-pass DOM walk that splits a reflowable XHTML body into text and standalone-illustration segments,
/// preserving reading order. Inline images (gaiji, icons inside a sentence) never split a paragraph.
final class XHTMLContentWalker {
    private static let skippedTags: Set<String> = [
        "head", "title", "script", "style", "noscript", "template", "rt", "rtc", "rp", "desc", "metadata", "iframe", "object",
    ]
    private static let blockTags: Set<String> = [
        "p", "div", "section", "article", "aside", "header", "footer", "main", "nav", "blockquote", "figure",
        "figcaption", "ul", "ol", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "td", "th",
        "caption", "hr", "address", "center", "body", "html", "details", "summary", "pre",
        "h1", "h2", "h3", "h4", "h5", "h6",
    ]
    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    private let baseDir: String
    private let imageExists: (String) -> Bool
    private(set) var segments: [XHTMLContentSegment] = []
    private(set) var builder = XHTMLTextBuilder()
    private var segmentTitle: String?
    private var usedHeadingTitle = false
    private var preDepth = 0
    private var svgDepth = 0

    init(baseDir: String, imageExists: @escaping (String) -> Bool) {
        self.baseDir = baseDir
        self.imageExists = imageExists
    }

    static func segments(of doc: Document, baseDir: String, imageExists: @escaping (String) -> Bool) -> [XHTMLContentSegment] {
        let walker = XHTMLContentWalker(baseDir: baseDir, imageExists: imageExists)
        if let body = doc.body() {
            walker.walkChildren(of: body)
        }
        walker.flushText()
        return walker.segments
    }

    // MARK: Traversal

    func walkChildren(of element: Element) {
        for child in element.getChildNodes() {
            walk(child)
        }
    }

    func walk(_ node: Node) {
        if let text = node as? TextNode {
            if svgDepth == 0 {
                builder.appendText(text.getWholeText(), preserveWhitespace: preDepth > 0)
            }
            return
        }
        guard let element = node as? Element else { return }
        let tag = Self.localName(of: element)
        if Self.skippedTags.contains(tag) || Self.isHidden(element) {
            return
        }
        switch tag {
            case "br":
                if svgDepth == 0 {
                    builder.lineBreak()
                }
            case "img", "image":
                handleImage(element)
            case "svg":
                svgDepth += 1
                walkChildren(of: element)
                svgDepth -= 1
            case "ruby":
                walkRuby(element)
            default:
                walkContainer(element, tag: tag)
        }
    }

    private func walkContainer(_ element: Element, tag: String) {
        if Self.headingTags.contains(tag), takeHeadingTitle(from: element) {
            return
        }
        let isBlock = Self.blockTags.contains(tag)
        if isBlock {
            builder.blockBreak()
        }
        if tag == "pre" {
            preDepth += 1
        }
        walkChildren(of: element)
        if tag == "pre" {
            preDepth -= 1
        }
        if isBlock {
            builder.blockBreak()
        }
    }

    /// Uses a heading as the page title only when it is the first content of the file's first text segment, and
    /// removes it from the body so the reader never draws it twice.
    private func takeHeadingTitle(from element: Element) -> Bool {
        guard !usedHeadingTitle, segmentTitle == nil, builder.isEmpty, svgDepth == 0 else { return false }
        // A heading wrapping a standalone illustration is not a plain title: walk it normally.
        guard let heading = plainText(of: element, lineSeparator: " "),
              !heading.allSatisfy(XHTMLTextBuilder.isBlankCharacter) else { return false }
        segmentTitle = heading
        usedHeadingTitle = true
        return true
    }

    /// Text of `element` without adding it to the page; ruby readings are left out. `nil` when it holds a standalone
    /// illustration.
    func plainText(of element: Element, lineSeparator: String) -> String? {
        let saved = (builder, segments, segmentTitle)
        defer { (builder, segments, segmentTitle) = saved }
        builder = XHTMLTextBuilder()
        walkChildren(of: element)
        guard segments.count == saved.1.count else { return nil }
        return builder.finish().body.replacingOccurrences(of: "\n", with: lineSeparator)
    }

    /// Puts `reading` over `base`. Ignored when an illustration started a new page meanwhile.
    func annotate(_ base: RubyBase, reading: String) {
        guard base.segmentCount == segments.count else { return }
        builder.annotate(from: base.start, to: base.end, reading: reading)
    }

    // MARK: Images

    private func handleImage(_ element: Element) {
        guard let source = Self.imageSource(of: element) else { return }
        let resolved = EPUBParser.resolveRelative(source, baseDir: baseDir)
        guard imageExists(resolved) else { return }
        if svgDepth == 0, isInlineImage(element) {
            let alt = ((try? element.attr("alt")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !alt.isEmpty {
                builder.appendText(alt, preserveWhitespace: false)
            }
            return
        }
        flushText()
        if segments.last != .image(archivePath: resolved) {
            segments.append(.image(archivePath: resolved))
        }
    }

    /// Inline glyph = `gaiji` class or visible text on the same line (no `<br>` / block boundary in between).
    /// `<p><img/><br/>Figure 1</p>` therefore keeps its illustration page.
    private func isInlineImage(_ element: Element) -> Bool {
        let className = ((try? element.attr("class")) ?? "").lowercased()
        if className.contains("gaiji") || builder.currentLineHasText {
            return true
        }
        var node: Node = element
        while true {
            var sibling = node.nextSibling()
            while let current = sibling {
                switch Self.lineContinuation(of: current) {
                    case .visibleText: return true
                    case .lineEnd: return false
                    case .transparent: sibling = current.nextSibling()
                }
            }
            guard let parent = node.parent() as? Element else { return false }
            let tag = Self.localName(of: parent)
            if Self.blockTags.contains(tag) || tag == "svg" {
                return false
            }
            node = parent
        }
    }

    private enum LineContinuation {
        case visibleText, lineEnd, transparent
    }

    private static func lineContinuation(of node: Node) -> LineContinuation {
        if let text = node as? TextNode {
            return text.getWholeText().allSatisfy(XHTMLTextBuilder.isBlankCharacter) ? .transparent : .visibleText
        }
        guard let element = node as? Element else { return .transparent }
        let tag = localName(of: element)
        if tag == "br" || blockTags.contains(tag) {
            return .lineEnd
        }
        if skippedTags.contains(tag) || tag == "svg" || isHidden(element) {
            return .transparent
        }
        return hasVisibleText(element) ? .visibleText : .transparent
    }

    private func flushText() {
        let block = builder.finish()
        if !block.body.isEmpty || segmentTitle != nil {
            segments.append(.text(title: segmentTitle, body: block.body, rubyAnnotations: block.rubyAnnotations))
        }
        builder = XHTMLTextBuilder()
        segmentTitle = nil
    }

    // MARK: Helpers

    static func localName(of element: Element) -> String {
        let tag = element.tagNameNormal()
        guard let colon = tag.lastIndex(of: ":") else { return tag }
        return String(tag[tag.index(after: colon)...])
    }

    static func imageSource(of element: Element) -> String? {
        guard let attrs = element.getAttributes() else { return nil }
        for attr in attrs {
            let key = attr.getKey().lowercased()
            guard key == "src" || key == "href" || key.hasSuffix(":href") else { continue }
            let value = attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, !value.hasPrefix("data:") {
                return value
            }
        }
        return nil
    }

    static func isHidden(_ element: Element) -> Bool {
        if element.hasAttr("hidden") {
            return true
        }
        guard element.hasAttr("style") else { return false }
        let style = ((try? element.attr("style")) ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        return style.contains("display:none") || style.contains("visibility:hidden")
    }

    private static func hasVisibleText(_ element: Element) -> Bool {
        for child in element.getChildNodes() {
            if let text = child as? TextNode {
                if !text.getWholeText().allSatisfy(XHTMLTextBuilder.isBlankCharacter) {
                    return true
                }
            } else if let nested = child as? Element {
                let tag = localName(of: nested)
                if skippedTags.contains(tag) || tag == "svg" || isHidden(nested) {
                    continue
                }
                if hasVisibleText(nested) {
                    return true
                }
            }
        }
        return false
    }
}
