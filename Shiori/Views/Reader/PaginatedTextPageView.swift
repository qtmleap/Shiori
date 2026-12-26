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

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows page `pageIndex` (clamped) of `layout`. A palette-only change just repaints.
    func configure(layout: TextChapterLayout, pageIndex: Int, palette: TextChapterPalette) {
        self.layout = layout
        self.pageIndex = min(max(pageIndex, 0), layout.pageCount - 1)
        self.palette = palette
        backgroundColor = palette.background
        accessibilityLabel = layout.pageText(forPageIndex: self.pageIndex)
        setNeedsDisplay()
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
