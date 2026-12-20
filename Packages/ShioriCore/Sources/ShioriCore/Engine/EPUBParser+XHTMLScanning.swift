import Foundation
import SwiftSoup

extension EPUBParser {
    private static let fastImgSrcRegex = NSRegularExpression.literal(
        pattern: #"<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive],
    )
    private static let fastSvgImageHrefRegex = NSRegularExpression.literal(
        pattern: #"<image\b[^>]*?\b(?:xlink:)?href\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive],
    )
    private static let fastViewportRegex = NSRegularExpression.literal(
        pattern: #"<meta\b[^>]*?\bname\s*=\s*["']viewport["'][^>]*?\bcontent\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive],
    )
    private static let viewportWidthRegex = NSRegularExpression.literal(
        pattern: #"width\s*=\s*(\d+(?:\.\d+)?)"#,
        options: [.caseInsensitive],
    )
    private static let viewportHeightRegex = NSRegularExpression.literal(
        pattern: #"height\s*=\s*(\d+(?:\.\d+)?)"#,
        options: [.caseInsensitive],
    )

    static func fastExtractImageSources(from html: String) -> [String] {
        let range = NSRange(html.startIndex..., in: html)
        var sources: [String] = []
        for match in fastImgSrcRegex.matches(in: html, options: [], range: range) where match.numberOfRanges > 1 {
            if let range = Range(match.range(at: 1), in: html) {
                sources.append(String(html[range]))
            }
        }
        for match in fastSvgImageHrefRegex.matches(in: html, options: [], range: range) where match.numberOfRanges > 1 {
            if let range = Range(match.range(at: 1), in: html) {
                sources.append(String(html[range]))
            }
        }
        return sources
    }

    static func fastHasWideViewport(in html: String) -> Bool {
        let range = NSRange(html.startIndex..., in: html)
        guard let vpMatch = fastViewportRegex.firstMatch(in: html, options: [], range: range),
              vpMatch.numberOfRanges > 1,
              let contentRange = Range(vpMatch.range(at: 1), in: html)
        else {
            return false
        }
        let content = String(html[contentRange])
        let cRange = NSRange(content.startIndex..., in: content)
        guard let wMatch = viewportWidthRegex.firstMatch(in: content, options: [], range: cRange),
              let hMatch = viewportHeightRegex.firstMatch(in: content, options: [], range: cRange),
              let wRange = Range(wMatch.range(at: 1), in: content),
              let hRange = Range(hMatch.range(at: 1), in: content),
              let width = Double(content[wRange]),
              let height = Double(content[hRange]),
              height > 0
        else {
            return false
        }
        return width > height * 1.18
    }

    static func extractImageSources(from doc: Document) -> [String] {
        var results: [String] = []
        guard let nodes = try? doc.select("img, image").array() else {
            return []
        }
        for node in nodes {
            if let attrs = node.getAttributes() {
                for attr in attrs {
                    let key = attr.getKey().lowercased()
                    if key == "src" || key == "href" || key.hasSuffix(":href") {
                        let val = attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !val.isEmpty && !val.hasPrefix("data:") {
                            results.append(val)
                            break
                        }
                    }
                }
            }
        }
        return results
    }
}
