import CoreText
import ShioriCore
import UIKit

// MARK: - Metrics

/// Page geometry of one paginated text chapter, in view coordinates (top-left origin).
///
/// Margins have floors larger than the status bar and home indicator, so showing or hiding the HUD
/// (top inset `0` <-> `20`/`24`) does not move the text or repaginate the chapter.
struct TextPageMetrics: Hashable, Sendable {
    let viewportSize: CGSize
    let textRect: CGRect
    let vertical: Bool
    /// Decides the page breaks as much as the text area does, so it is part of every pagination key.
    let lineSpacing: TextLineSpacingPreset

    /// Longest horizontal-writing line with standard margins, in body characters (wide screens center the column).
    static let maxHorizontalMeasure: CGFloat = 38

    static func make(
        viewportSize: CGSize, safeAreaInsets: UIEdgeInsets, style: TextReadingStyle, options: TextLayoutOptions = .init(),
    ) -> TextPageMetrics {
        let margin = options.margin.pageInsets
        let top = max(safeAreaInsets.top, 28) + margin.top
        let bottom = max(safeAreaInsets.bottom, 20) + margin.bottom
        // Symmetric, so facing curl pages line up in landscape.
        let side = max(safeAreaInsets.left, safeAreaInsets.right, 20) + margin.left
        var width = max(viewportSize.width - side * 2, 0)
        if !style.vertical {
            let measure = maxHorizontalMeasure * options.margin.measureScale
            width = min(width, CGFloat(TextReadingStyle.clampedSize(style.size)) * measure)
        }
        let rect = CGRect(
            x: ((viewportSize.width - width) / 2).rounded(.down),
            y: top,
            width: width.rounded(.down),
            height: max(viewportSize.height - top - bottom, 0).rounded(.down),
        )
        return TextPageMetrics(
            viewportSize: viewportSize, textRect: rect, vertical: style.vertical, lineSpacing: options.lineSpacing,
        )
    }

    /// `textRect` in CoreText's bottom-left-origin coordinates.
    var coreTextRect: CGRect {
        CGRect(
            x: textRect.minX,
            y: viewportSize.height - textRect.maxY,
            width: textRect.width,
            height: textRect.height,
        )
    }

    /// `CGSize` / `CGRect` are only `Hashable` from iOS 18.
    func hash(into hasher: inout Hasher) {
        for value in [viewportSize.width, viewportSize.height, textRect.minX, textRect.minY] {
            hasher.combine(value)
        }
        hasher.combine(textRect.width)
        hasher.combine(textRect.height)
        hasher.combine(vertical)
        hasher.combine(lineSpacing)
    }
}

// MARK: - Pagination result

/// Page breaks of one chapter as plain values. No CoreText object ever leaves the context that created it.
struct TextChapterPaginationResult: Sendable, Equatable {
    let content: TextChapterContent
    let style: TextReadingStyle
    let metrics: TextPageMetrics
    /// Contiguous UTF-16 ranges covering `content.text`; never empty.
    let pageRanges: [NSRange]
    /// Pages where not even one character fits; their frame shows nothing.
    let overflowingPages: Set<Int>
    /// `false` for an empty chapter or a degenerate viewport: there is nothing to draw.
    let isRenderable: Bool
}

struct TextPaginationRequest: Sendable {
    /// Book page of the chapter.
    let pageIndex: Int
    let title: String?
    let body: String
    var rubyAnnotations: [EPUBRubyAnnotation] = []
    let style: TextReadingStyle
    let metrics: TextPageMetrics
}

// MARK: - Layout

/// One chapter split into discrete pages.
///
/// `pageRanges` are contiguous UTF-16 ranges over `text` (the title, when present, followed by the body) and cover it
/// completely. There is always at least one page. Page indices here are pages *within* the chapter.
///
/// Reading position is a character anchor: `progress` is the page's first character divided by the text length.
/// Store it on user page turns only; re-storing it after a reflow would creep towards the chapter start.
///
/// Frames are built on the main actor, one page at a time, and only a few are kept.
@MainActor
final class TextChapterLayout {
    nonisolated let result: TextChapterPaginationResult
    private nonisolated let length: Int

    private var cachedFrames: [Int: CTFrame] = [:]
    /// Least recently used first.
    private var frameOrder: [Int] = []
    private static let frameCapacity = 3

    nonisolated init(result: TextChapterPaginationResult) {
        self.result = result
        length = result.content.text.utf16.count
    }

    nonisolated var text: String {
        result.content.text
    }

    nonisolated var metrics: TextPageMetrics {
        result.metrics
    }

    nonisolated var pageRanges: [NSRange] {
        result.pageRanges
    }

    nonisolated var pageCount: Int {
        result.pageRanges.count
    }

    nonisolated var textRect: CGRect {
        result.metrics.textRect
    }

    nonisolated var vertical: Bool {
        result.metrics.vertical
    }

    /// Laid-out page, or `nil` for an empty chapter, a degenerate viewport or an invalid index.
    func frame(forPageIndex index: Int) -> CTFrame? {
        guard result.isRenderable, pageRanges.indices.contains(index),
              let frame = cachedFrames[index] ?? makeFrame(forPageIndex: index) else { return nil }
        cachedFrames[index] = frame
        frameOrder.removeAll { $0 == index }
        frameOrder.append(index)
        while frameOrder.count > Self.frameCapacity {
            cachedFrames[frameOrder.removeFirst()] = nil
        }
        return frame
    }

    private func makeFrame(forPageIndex index: Int) -> CTFrame? {
        let page = pageRanges[index]
        // The same call pagination made, so the page breaks match exactly. Never throws without cancellation checks.
        let laidOut = try? TextPaginator.makePageFrame(
            result.content, style: result.style, metrics: metrics, location: page.location, checkCancellation: false,
        )
        assert(laidOut?.visibleLength == page.length || result.overflowingPages.contains(index))
        return laidOut?.frame
    }

    /// Plain text shown on a page (used for accessibility).
    nonisolated func pageText(forPageIndex index: Int) -> String {
        guard pageRanges.indices.contains(index) else { return "" }
        return (text as NSString).substring(with: pageRanges[index])
    }

    /// Whether any ruby base lies, at least partly, on the page.
    nonisolated func hasRuby(onPageIndex index: Int) -> Bool {
        guard pageRanges.indices.contains(index) else { return false }
        let page = pageRanges[index]
        return result.content.rubyAnnotations.contains {
            $0.location < NSMaxRange(page) && $0.location + $0.length > page.location
        }
    }

    /// Position (0 ..< 1) of the page's first character.
    nonisolated func progress(forPageIndex index: Int) -> Double {
        guard length > 0 else { return 0 }
        let clamped = min(max(index, 0), pageCount - 1)
        return Double(pageRanges[clamped].location) / Double(length)
    }

    /// Page containing the character at `progress`; `<= 0` is the first page, `>= 1` the last.
    nonisolated func pageIndex(forProgress progress: Double) -> Int {
        guard progress > 0, length > 0 else { return 0 }
        guard progress < 1 else { return pageCount - 1 }
        let offset = Int((progress * Double(length)).rounded())
        var low = 0
        var high = pageCount - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if pageRanges[middle].location <= offset {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }
}

// MARK: - Paginator

/// Splits a chapter into CoreText frames, one per page. Frames carry no colour (see `TextPageTypography`).
///
/// No framesetter ever gets the whole chapter: once its string exceeds 10,240 UTF-16 units CoreText silently stops
/// applying vertical glyphs and breaks lines differently. Every page is laid out from a window starting at its
/// first character instead.
enum TextPaginator {
    static let maximumWindowLength = 8192
    /// A page ending closer to its window's end than this is laid out again with more text.
    private static let windowSlack = 128

    /// Synchronous pagination on the caller's thread; the reader goes through `TextPaginationCache.paginate`.
    @MainActor
    static func paginate(
        title: String?,
        body: String,
        style: TextReadingStyle,
        metrics: TextPageMetrics,
        rubyAnnotations: [EPUBRubyAnnotation] = [],
    ) -> TextChapterLayout {
        let request = TextPaginationRequest(
            pageIndex: 0, title: title, body: body, rubyAnnotations: rubyAnnotations, style: style, metrics: metrics,
        )
        // Only cancellation throws, and it is not checked here.
        let result = (try? computePagination(request, checkCancellation: false)) ?? unrendered(
            TextChapterContent(title: title, body: body), style: style, metrics: metrics,
        )
        return TextChapterLayout(result: result)
    }

    /// Safe to run off the main thread: every CoreText object stays local to this call.
    static func computePagination(
        _ request: TextPaginationRequest, checkCancellation: Bool = true,
    ) throws -> TextChapterPaginationResult {
        if checkCancellation {
            try Task.checkCancellation()
        }
        let content = TextChapterContent(
            title: request.title, body: request.body, rubyAnnotations: request.rubyAnnotations,
        )
        let style = request.style
        let metrics = request.metrics
        let length = content.text.utf16.count
        // A viewport too small for a few characters (e.g. `.zero` before layout) must not yield one page per glyph.
        let minimumSide = CGFloat(TextReadingStyle.clampedSize(style.size)) * 4
        guard length > 0, metrics.textRect.width >= minimumSide, metrics.textRect.height >= minimumSide else {
            return unrendered(content, style: style, metrics: metrics)
        }
        let string = content.text as NSString

        var ranges: [NSRange] = []
        var overflowing: Set<Int> = []
        var location = 0
        while location < length {
            if checkCancellation {
                try Task.checkCancellation()
            }
            // Frames are temporaries: draining them keeps the peak footprint of a long chapter flat.
            var count = try autoreleasepool {
                try makePageFrame(
                    content, style: style, metrics: metrics, location: location,
                    checkCancellation: checkCancellation,
                ).visibleLength
            }
            if count <= 0 {
                // Nothing fits: still advance by one composed character so pagination terminates.
                count = NSMaxRange(string.rangeOfComposedCharacterSequence(at: location)) - location
                overflowing.insert(ranges.count)
            }
            count = min(count, length - location)
            ranges.append(NSRange(location: location, length: count))
            location += count
        }
        return TextChapterPaginationResult(
            content: content, style: style, metrics: metrics, pageRanges: ranges,
            overflowingPages: overflowing, isRenderable: true,
        )
    }

    /// The page starting at UTF-16 offset `location`: the one way a page is laid out, for pagination and drawing.
    static func makePageFrame(
        _ content: TextChapterContent,
        style: TextReadingStyle,
        metrics: TextPageMetrics,
        location: Int,
        checkCancellation: Bool,
    ) throws -> (frame: CTFrame, visibleLength: Int) {
        let string = content.text as NSString
        let length = string.length
        // Room for a page of full-width characters and a quarter more; narrower text grows the window.
        let em = CGFloat(TextReadingStyle.clampedSize(style.size))
        let area = metrics.textRect.width * metrics.textRect.height
        let capacity = Int(area / (em * em * metrics.lineSpacing.lineHeightMultiple))
        var size = min(max(capacity + capacity / 4 + windowSlack * 2, 512), maximumWindowLength)
        while true {
            let end = min(location + size, length)
            let composed = string.rangeOfComposedCharacterSequences(
                for: NSRange(location: location, length: end - location),
            )
            let window = NSRange(location: location, length: NSMaxRange(composed) - location)
            let attributed = try TextPageTypography.attributedString(
                for: content, range: window, style: style, lineSpacing: metrics.lineSpacing,
                checkCancellation: checkCancellation,
            )
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let path = CGPath(rect: metrics.coreTextRect, transform: nil)
            let progression: CTFrameProgression = metrics.vertical ? .rightToLeft : .topToBottom
            let attributes = [
                kCTFrameProgressionAttributeName: NSNumber(value: progression.rawValue),
            ] as CFDictionary
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, attributes)
            let visible = CTFrameGetVisibleStringRange(frame).length
            if NSMaxRange(window) < length, size < maximumWindowLength, visible + windowSlack > window.length {
                size = min(size * 2, maximumWindowLength)
                continue
            }
            return (frame, visible)
        }
    }

    private static func unrendered(
        _ content: TextChapterContent, style: TextReadingStyle, metrics: TextPageMetrics,
    ) -> TextChapterPaginationResult {
        TextChapterPaginationResult(
            content: content, style: style, metrics: metrics,
            pageRanges: [NSRange(location: 0, length: content.text.utf16.count)],
            overflowingPages: [], isRenderable: false,
        )
    }
}
