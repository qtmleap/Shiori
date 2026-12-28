import Foundation
import SwiftSoup
import ZIPFoundation

extension EPUBParser {
    private static let invisibleBlockRegex = NSRegularExpression.literal(
        pattern: #"<!--.*?-->|<(svg|script|style|title|head|noscript)\b[^>]*>.*?</\1\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators],
    )
    private static let tagRegex = NSRegularExpression.literal(pattern: #"<[^>]*>"#)
    private static let blankEntityRegex = NSRegularExpression.literal(
        pattern: #"&(?:nbsp|#160|#x0*a0|#12288|#x3000|#8203|#x200b|ensp|emsp|thinsp);"#,
        options: [.caseInsensitive],
    )

    /// Extracts the reading-order segments of one spine XHTML document.
    ///
    /// Fixed-layout pages and image-only pages keep the regex fast path (no DOM parse), so manga books stay fast
    /// and never gain phantom text from `<title>`, SVG `<title>`/`<desc>` or `alt` attributes. Pages carrying visible
    /// prose are parsed once and walked in document order, interleaving text and illustration segments.
    static func spineDocumentSegments(
        html: String,
        resolvedPath: String,
        isFixedLayoutItem: Bool,
        entryLookup: [String: Entry],
    ) -> [XHTMLContentSegment] {
        let xhtmlDir = (resolvedPath as NSString).deletingLastPathComponent
        let exists: (String) -> Bool = { entryLookup[$0] != nil || entryLookup[$0.lowercased()] != nil }
        let matchedImages = fastExtractImageSources(from: html)
            .map { resolveRelative($0, baseDir: xhtmlDir) }
            .filter(exists)
        let imageSegments = matchedImages.map { XHTMLContentSegment.image(archivePath: $0) }

        if !matchedImages.isEmpty, isFixedLayoutItem || !hasVisibleBodyText(html) {
            return imageSegments
        }
        guard let doc = try? SwiftSoup.parse(html) else { return imageSegments }
        return XHTMLContentWalker.segments(of: doc, baseDir: xhtmlDir, imageExists: exists)
    }

    static func pages(
        from segments: [XHTMLContentSegment],
        firstPageID: Int,
        sourceHref: String,
        spreadHint: String?,
    ) -> [EPUBPage] {
        segments.enumerated().map { offset, segment in
            let content: EPUBPageContent = switch segment {
                case let .image(path): .image(archivePath: path)
                case let .text(title, body, rubies): .text(title: title, body: body, rubyAnnotations: rubies)
            }
            return EPUBPage(id: firstPageID + offset, content: content, sourceHref: sourceHref, spreadHint: spreadHint)
        }
    }

    /// Cheap regex gate: does the `<body>` contain any visible character outside SVG / script / style / comments?
    static func hasVisibleBodyText(_ html: String) -> Bool {
        var body = Substring(html)
        if let open = html.range(of: "<body", options: .caseInsensitive) {
            body = html[open.lowerBound...]
            if let close = body.range(of: "</body", options: [.caseInsensitive, .backwards]) {
                body = body[..<close.lowerBound]
            }
        }
        var stripped = String(body)
        for regex in [invisibleBlockRegex, tagRegex, blankEntityRegex] {
            stripped = regex.stringByReplacingMatches(
                in: stripped,
                range: NSRange(stripped.startIndex..., in: stripped),
                withTemplate: " ",
            )
        }
        return stripped.contains { !XHTMLTextBuilder.isBlankCharacter($0) }
    }

    /// `true` when the book or this spine item is pre-paginated (fixed layout), honoring per-item overrides.
    static func isFixedLayoutSpineItem(bookIsFixedLayout: Bool, itemProperties: String?) -> Bool {
        let properties = (itemProperties ?? "").lowercased()
        if properties.contains("rendition:layout-reflowable") {
            return false
        }
        return bookIsFixedLayout || properties.contains("rendition:layout-pre-paginated")
    }
}
