import CoreText
import ShioriCore
import UIKit

/// Builds the CoreText attributed string of a paginated text chapter.
///
/// No colour is baked in: glyphs take the context fill colour at draw time, so theme and warmth changes repaint
/// without repaginating. In vertical writing, Japanese characters use upright vertical forms, Latin text lies
/// sideways and short digit / `!?` runs request native 縦中横. Ruby sits `before` the line (above horizontal lines,
/// right of vertical columns).
///
/// Everything here is free of actor isolation: the paginator builds page windows off the main thread, and the main
/// actor rebuilds only the window of the page it draws.
enum TextPageTypography {
    static let lineHeightMultiple: CGFloat = 1.85
    static let titleScale: CGFloat = 1.3
    static let rubySizeFactor: CGFloat = 0.5

    static let verticalFormsKey = NSAttributedString.Key(kCTVerticalFormsAttributeName as String)
    static let tateChuYokoKey = NSAttributedString.Key(kCTHorizontalInVerticalFormsAttributeName as String)
    static let baselineOffsetKey = NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)
    static let rubyKey = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
    private static let languageKey = NSAttributedString.Key(kCTLanguageAttributeName as String)
    private static let contextColorKey = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)

    /// UTF-16 units between two cancellation checks.
    private static let cancellationStride = 4096
    /// Context built around a window so that 縦中横 look-arounds see the same neighbours as in the whole chapter.
    private static let windowPadding = 16

    static func attributedString(
        title: String?,
        body: String,
        style: TextReadingStyle,
        rubyAnnotations: [EPUBRubyAnnotation] = [],
    ) -> NSAttributedString {
        let content = TextChapterContent(title: title, body: body, rubyAnnotations: rubyAnnotations)
        // Never throws without `checkCancellation`.
        return (try? attributedString(for: content, style: style, checkCancellation: false))
            ?? NSAttributedString(string: content.text)
    }

    static func attributedString(
        for content: TextChapterContent,
        style: TextReadingStyle,
        checkCancellation: Bool,
    ) throws -> NSMutableAttributedString {
        let size = CGFloat(TextReadingStyle.clampedSize(style.size))
        let font = TextChapterFonts.uiFont(for: style.font, size: size)
        let result = NSMutableAttributedString(string: content.text, attributes: [
            .font: font,
            .paragraphStyle: paragraphStyle(font: font, spacing: 0),
            languageKey: "ja",
            contextColorKey: true,
        ])
        let headingLength = min(content.headingLengthUTF16, result.length)
        if headingLength > 0 {
            let headingFont = titleFont(for: style.font, size: size * titleScale)
            result.addAttributes([
                .font: headingFont,
                .paragraphStyle: paragraphStyle(font: headingFont, spacing: size),
            ], range: NSRange(location: 0, length: headingLength))
        }
        result.beginEditing()
        defer { result.endEditing() }
        if style.vertical {
            try applyVerticalForms(to: result, checkCancellation: checkCancellation)
            try applyTateChuYoko(to: result, ruby: content.rubyAnnotations, checkCancellation: checkCancellation)
        }
        try applyRuby(content.rubyAnnotations, to: result, checkCancellation: checkCancellation)
        return result
    }

    /// The attributed substring of `range`, built from the surrounding characters only. Its attributes equal those
    /// of the same range in the attributed string of the whole chapter.
    static func attributedString(
        for content: TextChapterContent, range: NSRange, style: TextReadingStyle, checkCancellation: Bool,
    ) throws -> NSAttributedString {
        let string = content.text as NSString
        let lower = max(range.location - windowPadding, 0)
        let upper = min(NSMaxRange(range) + windowPadding, string.length)
        let window = string.rangeOfComposedCharacterSequences(for: NSRange(location: lower, length: upper - lower))
        // A ruby cut by the window edge keeps its annotation on the remaining characters, as in the whole string.
        let ruby = rubyAnnotations(content.rubyAnnotations, intersecting: window).map { annotation in
            let start = max(annotation.location, window.location)
            let end = min(annotation.location + annotation.length, NSMaxRange(window))
            return EPUBRubyAnnotation(location: start - window.location, length: end - start, reading: annotation.reading)
        }
        let part = TextChapterContent(
            text: string.substring(with: window),
            headingLengthUTF16: max(content.headingLengthUTF16 - window.location, 0),
            rubyAnnotations: ruby,
        )
        let built = try attributedString(for: part, style: style, checkCancellation: checkCancellation)
        return built.attributedSubstring(from: NSRange(location: range.location - window.location, length: range.length))
    }

    /// Whether a character stands upright in vertical writing (a simplification of UAX #50 `text-orientation: mixed`).
    static func isUpright(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
            // § © ® ° ± ¶ × ÷
            case 0xA7, 0xA9, 0xAE, 0xB0, 0xB1, 0xB6, 0xD7, 0xF7: true
            // Latin, Greek, Cyrillic and other alphabetic scripts, then half-width kana.
            case ..<0x2000, 0xFF61 ... 0xFFDC: false
            default: true
        }
    }

    /// `sorted` is ordered and non-overlapping, so its ends are ordered too.
    private static func rubyAnnotations(
        _ sorted: [EPUBRubyAnnotation], intersecting range: NSRange,
    ) -> ArraySlice<EPUBRubyAnnotation> {
        var low = 0
        var high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle].location + sorted[middle].length <= range.location { low = middle + 1 } else { high = middle }
        }
        var end = low
        while end < sorted.count, sorted[end].location < NSMaxRange(range) {
            end += 1
        }
        return sorted[low ..< end]
    }

    /// Line (or column) pitch is `lineHeightMultiple` em. CoreText adds the font's leading (0.5 em for Hiragino) on
    /// top of the line height, so it is taken out here.
    private static func paragraphStyle(font: UIFont, spacing: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let height = font.pointSize * lineHeightMultiple - max(font.leading, 0)
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.paragraphSpacing = spacing
        style.lineBreakMode = .byWordWrapping
        return style
    }

    /// Heavier face of the body family; Maru Gothic has no bold weight and keeps its regular one.
    private static func titleFont(for font: TextReadingStyle.Font, size: CGFloat) -> UIFont {
        let name: String? = switch font {
            case .mincho: "HiraMinProN-W6"
            case .gothic: "HiraginoSans-W6"
            case .rounded: nil
        }
        return name.flatMap { UIFont(name: $0, size: size) } ?? TextChapterFonts.uiFont(for: font, size: size)
    }

    /// Marks upright runs, and moves the baseline of sideways runs to the column's center. Without that, Latin text
    /// sits off-center and makes the column pitch uneven.
    private static func applyVerticalForms(
        to result: NSMutableAttributedString, checkCancellation: Bool,
    ) throws {
        // Consecutive characters of one orientation, as (start, upright).
        var run: (start: Int, upright: Bool)?
        var offset = 0
        var nextCheck = 0
        // A chapter has thousands of runs but at most two fonts (body and heading).
        var verticalFonts: [FontKey: UIFont] = [:]
        func closeRun() {
            guard let run else { return }
            let range = NSRange(location: run.start, length: offset - run.start)
            if run.upright {
                result.addAttribute(verticalFormsKey, value: true, range: range)
                requestVerticalGlyphs(range, in: result, fonts: &verticalFonts)
            } else {
                centerSideways(range, in: result)
            }
        }
        for scalar in result.string.unicodeScalars {
            if checkCancellation, offset >= nextCheck {
                try Task.checkCancellation()
                nextCheck = offset + cancellationStride
            }
            let upright = isUpright(scalar)
            if run?.upright != upright {
                closeRun()
                run = (offset, upright)
            }
            offset += UTF16.width(scalar)
        }
        closeRun()
    }

    private struct FontKey: Hashable {
        let name: String
        let size: CGFloat
    }

    /// Asks CoreText for vertical metrics and `vert` glyphs explicitly, on top of the vertical forms attribute.
    private static func requestVerticalGlyphs(
        _ range: NSRange, in result: NSMutableAttributedString, fonts: inout [FontKey: UIFont],
    ) {
        result.enumerateAttribute(.font, in: range) { value, part, _ in
            guard let font = value as? UIFont else { return }
            let key = FontKey(name: font.fontName, size: font.pointSize)
            let vertical = fonts[key] ?? verticalFont(font)
            fonts[key] = vertical
            result.addAttribute(.font, value: vertical, range: part)
        }
    }

    private static func verticalFont(_ font: UIFont) -> UIFont {
        let feature: [CFString: Any] = [kCTFontOpenTypeFeatureTag: "vert", kCTFontOpenTypeFeatureValue: 1]
        let descriptor = font.fontDescriptor.addingAttributes([
            .init(rawValue: kCTFontOrientationAttribute as String): CTFontOrientation.vertical.rawValue,
            .init(rawValue: kCTFontFeatureSettingsAttribute as String): [feature],
        ])
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private static func centerSideways(_ range: NSRange, in result: NSMutableAttributedString) {
        result.enumerateAttribute(.font, in: range) { value, part, _ in
            guard let font = value as? UIFont else { return }
            result.addAttribute(baselineOffsetKey, value: -(font.ascender + font.descender) / 2, range: part)
        }
    }

    /// 1-2 half-width digits or `!`/`?` that are not part of a longer word or number.
    private static let tateChuYokoRegex: NSRegularExpression = {
        let pattern = #"(?<![0-9A-Za-z!?]|[0-9][.,])([0-9]{1,2}|[!?]{1,2})(?![0-9A-Za-z!?]|[.,][0-9])"#
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("Invalid tate-chu-yoko pattern: \(error)")
        }
    }()

    /// Ranges carrying ruby are left alone: CoreText cannot combine both on one run.
    private static func applyTateChuYoko(
        to result: NSMutableAttributedString, ruby: [EPUBRubyAnnotation], checkCancellation: Bool,
    ) throws {
        let text = result.string
        var ranges: [NSRange] = []
        tateChuYokoRegex.enumerateMatches(
            in: text,
            options: checkCancellation ? .reportProgress : [],
            range: NSRange(location: 0, length: result.length),
        ) { match, _, stop in
            if checkCancellation, Task.isCancelled { stop.pointee = true }
            if let match { ranges.append(match.range) }
        }
        if checkCancellation { try Task.checkCancellation() }
        for range in ranges where rubyAnnotations(ruby, intersecting: range).isEmpty {
            // Combined characters are already centered.
            result.removeAttribute(baselineOffsetKey, range: range)
            result.addAttributes([verticalFormsKey: true, tateChuYokoKey: range.length], range: range)
        }
    }

    private static func applyRuby(
        _ annotations: [EPUBRubyAnnotation], to result: NSMutableAttributedString, checkCancellation: Bool,
    ) throws {
        guard !annotations.isEmpty else { return }
        let attributes = [kCTRubyAnnotationSizeFactorAttributeName: rubySizeFactor] as CFDictionary
        var nextCheck = 0
        for ruby in annotations {
            if checkCancellation, ruby.location >= nextCheck {
                try Task.checkCancellation()
                nextCheck = ruby.location + cancellationStride
            }
            let annotation = CTRubyAnnotationCreateWithAttributes(
                .auto, .auto, .before, ruby.reading as CFString, attributes,
            )
            result.addAttribute(rubyKey, value: annotation, range: NSRange(location: ruby.location, length: ruby.length))
        }
    }
}
