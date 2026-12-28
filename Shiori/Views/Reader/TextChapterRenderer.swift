import Foundation
import ShioriCore
import UIKit

// MARK: - Palette

/// Paper / ink colours shared by every text-EPUB surface (paged web view, Webtoon cells).
struct TextChapterPalette: Equatable {
    let background: UIColor
    let foreground: UIColor
    let backgroundHex: String
    let foregroundHex: String

    init(darkBackground: Bool, warmth: Double) {
        let bg: [CGFloat] = if darkBackground {
            [0.08, 0.08, 0.09]
        } else if warmth > 0.15 {
            [0.96, 0.92, 0.84]
        } else {
            [0.98, 0.98, 0.97]
        }
        let fg: [CGFloat] = darkBackground ? [0.90, 0.90, 0.90] : [0.14, 0.12, 0.10]
        background = UIColor(red: bg[0], green: bg[1], blue: bg[2], alpha: 1)
        foreground = UIColor(red: fg[0], green: fg[1], blue: fg[2], alpha: 1)
        backgroundHex = Self.hex(bg)
        foregroundHex = Self.hex(fg)
    }

    /// `#RRGGBB` for three 0...1 components.
    static func hex(_ rgb: [CGFloat]) -> String {
        let parts = rgb.map { min(max(Int(($0 * 255).rounded()), 0), 255) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }
}

// MARK: - Fonts

/// Japanese typefaces for each `TextReadingStyle.Font`, with system fallbacks when a face is missing.
enum TextChapterFonts {
    /// CSS `font-family` stack. Always ends with a generic family so WebKit can fall back.
    static func cssFamily(for font: TextReadingStyle.Font) -> String {
        switch font {
            case .mincho:
                #""Hiragino Mincho ProN", "Hiragino Mincho Pro", "YuMincho", "Yu Mincho", serif"#
            case .gothic:
                #""Hiragino Sans", "Hiragino Kaku Gothic ProN", "YuGothic", -apple-system, sans-serif"#
            case .rounded:
                #""Hiragino Maru Gothic ProN", ui-rounded, "Hiragino Sans", sans-serif"#
        }
    }

    /// PostScript names tried in order before the system fallback.
    static func postScriptNames(for font: TextReadingStyle.Font) -> [String] {
        switch font {
            case .mincho: ["HiraMinProN-W3", "HiraMinPro-W3"]
            case .gothic: ["HiraginoSans-W3", "HiraKakuProN-W3"]
            case .rounded: ["HiraMaruProN-W4", "HiraMaruPro-W4"]
        }
    }

    /// Body font; never fails (falls back to the system font with the closest design).
    static func uiFont(for font: TextReadingStyle.Font, size: CGFloat) -> UIFont {
        for name in postScriptNames(for: font) {
            if let face = UIFont(name: name, size: size) {
                return face
            }
        }
        let design: UIFontDescriptor.SystemDesign = switch font {
            case .mincho: .serif
            case .gothic: .default
            case .rounded: .rounded
        }
        let base = UIFont.systemFont(ofSize: size)
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}

// MARK: - HTML

/// Builds a static, script-free HTML document for one text chapter. All book text is escaped as plain text.
enum TextChapterRenderer {
    static let contentSecurityPolicy = "default-src 'none'; style-src 'unsafe-inline'"
    static let viewport = "width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover"

    static func html(
        title: String?,
        body: String,
        rubyAnnotations: [EPUBRubyAnnotation] = [],
        style: TextReadingStyle,
        palette: TextChapterPalette,
        options: TextLayoutOptions = .init(),
    ) -> String {
        let size = TextReadingStyle.clampedSize(style.size)
        let stylesheet = css(
            fontFamily: TextChapterFonts.cssFamily(for: style.font), size: size, palette: palette, options: options,
        )
        var markup = ""
        if let title, !title.isEmpty {
            markup += "<h1>\(inlineMarkup(title, vertical: style.vertical))</h1>\n"
        }
        markup += paragraphs(body, vertical: style.vertical, rubyAnnotations: rubyAnnotations)
        return """
        <!DOCTYPE html>
        <html lang="ja" class="\(style.vertical ? "vertical" : "horizontal")">
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <meta name="viewport" content="\(viewport)">
        <style>\(stylesheet)</style>
        </head>
        <body>
        \(markup)</body>
        </html>
        """
    }

    /// Escapes every HTML-significant character so book text can never become markup.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
                case "&": out += "&amp;"
                case "<": out += "&lt;"
                case ">": out += "&gt;"
                case "\"": out += "&quot;"
                case "'": out += "&#39;"
                case "\0": out += "\u{FFFD}"
                default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// One `<p>` per source line; empty lines become blank paragraphs so scene breaks survive.
    static func paragraphs(_ body: String, vertical: Bool, rubyAnnotations: [EPUBRubyAnnotation] = []) -> String {
        // The same normalization and validation as the CoreText paginator, which the annotation offsets rely on.
        let normalized = rubyAnnotations.isEmpty
            ? (body: body, rubyAnnotations: [])
            : TextChapterContent.normalize(body, rubyAnnotations: rubyAnnotations)
        let text = normalized.body as NSString
        var pending = normalized.rubyAnnotations[...]
        var out = ""
        text.enumerateSubstrings(
            in: NSRange(location: 0, length: text.length), options: .byLines,
        ) { line, range, _, _ in
            guard let line else { return }
            if line.allSatisfy(\.isWhitespace) {
                out += "<p class=\"blank\"><br></p>\n"
                pending = pending.drop { $0.location < NSMaxRange(range) }
                return
            }
            var markup = ""
            var cursor = range.location
            while let ruby = pending.first, ruby.location < NSMaxRange(range) {
                pending = pending.dropFirst()
                guard ruby.location >= cursor, ruby.location + ruby.length <= NSMaxRange(range) else { continue }
                let before = text.substring(with: NSRange(location: cursor, length: ruby.location - cursor))
                let base = text.substring(with: NSRange(location: ruby.location, length: ruby.length))
                markup += inlineMarkup(before, vertical: vertical)
                markup += "<ruby>\(escape(base))<rt>\(escape(ruby.reading))</rt></ruby>"
                cursor = ruby.location + ruby.length
            }
            let rest = text.substring(with: NSRange(location: cursor, length: NSMaxRange(range) - cursor))
            out += "<p>\(markup)\(inlineMarkup(rest, vertical: vertical))</p>\n"
        }
        return out
    }

    /// Escapes, then (vertical only) sets short half-width digit / `!?` runs upright (縦中横).
    static func inlineMarkup(_ text: String, vertical: Bool) -> String {
        let escaped = escape(text)
        guard vertical else { return escaped }
        let range = NSRange(escaped.startIndex..., in: escaped)
        return tateChuYokoRegex.stringByReplacingMatches(
            in: escaped,
            range: range,
            withTemplate: "<span class=\"tcy\">$1</span>",
        )
    }

    /// 1-2 half-width digits or `!`/`?` not touching other ASCII letters/digits (`&#39;` cannot match: it is
    /// preceded by `#`, which the look-behind rejects).
    private static let tateChuYokoRegex: NSRegularExpression = {
        let pattern = #"(?<![0-9A-Za-z#!?])([0-9]{1,2}|[!?]{1,2})(?![0-9A-Za-z;!?])"#
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid tate-chu-yoko pattern: \(error)")
        }
    }()

    /// Body text stays selectable (long press: Look Up, Copy); `TextChapterView` keeps selection and taps apart.
    static func css(
        fontFamily: String, size: Int, palette: TextChapterPalette, options: TextLayoutOptions = .init(),
    ) -> String {
        """
        :root{--margin:\(options.margin.paddingScale);--measure:\(options.margin.measureScale);}
        html{-webkit-text-size-adjust:100%;text-size-adjust:100%;background:\(palette.backgroundHex);\
        color:\(palette.foregroundHex);}
        html,body{margin:0;padding:0;}
        body{font-family:\(fontFamily);font-size:\(size)px;\
        line-height:\(options.lineSpacing.lineHeightMultiple);line-break:strict;word-break:normal;\
        overflow-wrap:break-word;hanging-punctuation:allow-end last;font-kerning:normal;\
        -webkit-user-select:text;user-select:text;\
        -webkit-tap-highlight-color:transparent;}
        p{margin:0;text-indent:0;}
        h1{font-size:1.3em;font-weight:bold;line-height:1.5;margin:0;}
        ruby{ruby-position:over;-webkit-ruby-position:before;}
        rt{font-size:0.5em;}
        html.vertical{writing-mode:vertical-rl;-webkit-writing-mode:vertical-rl;text-orientation:mixed;height:100%;}
        html.vertical body{height:100%;box-sizing:border-box;padding:calc(2.2em*var(--margin) + env(safe-area-inset-top)) \
        calc(1.8em*var(--margin) + env(safe-area-inset-right)) \
        calc(2.4em*var(--margin) + env(safe-area-inset-bottom)) \
        calc(1.8em*var(--margin) + env(safe-area-inset-left));}
        html.vertical h1{margin-left:1.6em;}
        html.vertical .tcy{text-combine-upright:all;-webkit-text-combine:horizontal;}
        html.horizontal body{max-width:calc(40em*var(--measure));margin:0 auto;\
        padding:calc(2.4em*var(--margin) + env(safe-area-inset-top)) \
        calc(1.4em*var(--margin) + env(safe-area-inset-right)) calc(4em + env(safe-area-inset-bottom)) \
        calc(1.4em*var(--margin) + env(safe-area-inset-left));}
        html.horizontal h1{margin-bottom:1.2em;}
        """
    }
}

// MARK: - Reading position

/// Reading progress (0 = chapter start, 1 = end) along the scroll axis of a text chapter.
///
/// Vertical text (`vertical-rl`) starts at the right edge and reads leftwards, so progress grows as the
/// horizontal offset shrinks. Horizontal text reads top to bottom.
struct TextScrollGeometry: Equatable {
    var vertical: Bool
    var contentSize: CGSize
    var viewportSize: CGSize

    var maxOffset: CGFloat {
        vertical
            ? max(contentSize.width - viewportSize.width, 0)
            : max(contentSize.height - viewportSize.height, 0)
    }

    /// A chapter scrolls along one axis only; across it, a laid-out document is exactly as large as the viewport.
    /// The empty page before that is 980 points wide with the viewport's aspect ratio, so on screens wider than 980
    /// points it is smaller than the viewport.
    var isLaidOut: Bool {
        let content = vertical ? contentSize.height : contentSize.width
        let viewport = vertical ? viewportSize.height : viewportSize.width
        return content > 0 && abs(content - viewport) <= 1
    }

    /// The whole chapter is on screen at once, so there is nothing to scroll (and no progress to report).
    var fitsInViewport: Bool {
        maxOffset <= 0.5
    }

    func progress(at offset: CGPoint) -> Double {
        let span = maxOffset
        guard span > 0.5 else { return 0 }
        let raw = vertical ? (span - offset.x) / span : offset.y / span
        return Double(min(max(raw, 0), 1))
    }

    func offset(for progress: Double) -> CGPoint {
        let clamped = CGFloat(min(max(progress, 0), 1))
        let span = maxOffset
        return vertical
            ? CGPoint(x: (span * (1 - clamped)).rounded(), y: 0)
            : CGPoint(x: 0, y: (span * clamped).rounded())
    }

    /// Offset one screenful (minus an overlap) forward / backward, or `nil` when already at that end.
    func pagedOffset(from offset: CGPoint, forward: Bool, overlap: CGFloat = 0.1) -> CGPoint? {
        let span = maxOffset
        let extent = vertical ? viewportSize.width : viewportSize.height
        let step = max(extent * (1 - overlap), 1)
        let current = vertical ? offset.x : offset.y
        let readingStep = vertical == forward ? -step : step
        // Vertical: forward = towards 0. Horizontal: forward = towards span.
        let canMove = vertical ? (forward ? current > 0.5 : current < span - 0.5)
            : (forward ? current < span - 0.5 : current > 0.5)
        guard canMove else { return nil }
        let target = min(max(current + readingStep, 0), span).rounded()
        return vertical ? CGPoint(x: target, y: offset.y) : CGPoint(x: offset.x, y: target)
    }
}
