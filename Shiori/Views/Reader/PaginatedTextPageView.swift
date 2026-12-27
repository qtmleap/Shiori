import CoreText
import UIKit

/// One static page of a paginated text chapter. It never scrolls; page turns belong to the enclosing pager.
///
/// Text is drawn at the layout's own coordinates and ignores this view's `safeAreaInsets`, so HUD changes
/// cannot shift it.
final class PaginatedTextPageView: UIView {
    private(set) var layout: TextChapterLayout?
    private(set) var pageIndex = 0
    private(set) var palette: TextChapterPalette?
    /// The page is drawn, not a text view, so the system offers no selection of its own.
    private(set) lazy var lookUp = TextLookUpInteraction(view: self) { [weak self] in self?.word(at: $0) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        _ = lookUp
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows page `pageIndex` (clamped) of `layout`. A palette-only change just repaints.
    func configure(layout: TextChapterLayout, pageIndex: Int, palette: TextChapterPalette) {
        if layout !== self.layout || pageIndex != self.pageIndex {
            lookUp.cancel()
        }
        self.layout = layout
        self.pageIndex = min(max(pageIndex, 0), layout.pageCount - 1)
        self.palette = palette
        backgroundColor = palette.background
        accessibilityLabel = layout.pageText(forPageIndex: self.pageIndex)
        setNeedsDisplay()
    }

    /// The word drawn at `point` (view coordinates).
    func word(at point: CGPoint) -> TextLookUpInteraction.Word? {
        guard let layout, let frame = layout.frame(forPageIndex: pageIndex) else { return nil }
        let height = layout.metrics.viewportSize.height
        let page = layout.pageRanges[pageIndex]
        // The frame starts at the page's first character; the word is looked up in the whole chapter.
        guard let hit = TextFrameHit(
            frame: frame, point: CGPoint(x: point.x, y: height - point.y), vertical: layout.vertical,
        ), let range = TextWordLocator.wordRange(in: layout.text, at: page.location + hit.index) else { return nil }
        let area = hit.rect(of: NSRange(location: range.location - page.location, length: range.length))
        return TextLookUpInteraction.Word(
            text: (layout.text as NSString).substring(with: range),
            rect: CGRect(x: area.minX, y: height - area.maxY, width: area.width, height: area.height),
        )
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let palette else { return }
        context.setFillColor(palette.background.cgColor)
        context.fill(bounds)
        guard let layout, let frame = layout.frame(forPageIndex: pageIndex) else { return }
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: 0, y: layout.metrics.viewportSize.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(palette.foreground.cgColor)
        if layout.hasRuby(onPageIndex: pageIndex) {
            // Drawing a ruby reading resets CoreText's fill colour to black for everything after it. Tinting the whole
            // glyph layer keeps the theme colour, still without baking a colour into the frame.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            CTFrameDraw(frame, context)
            context.setBlendMode(.sourceIn)
            context.setFillColor(palette.foreground.cgColor)
            context.fill(CGRect(origin: .zero, size: layout.metrics.viewportSize))
            context.endTransparencyLayer()
        } else {
            // The tint would also flatten colour emoji.
            CTFrameDraw(frame, context)
        }
        context.restoreGState()
    }
}
