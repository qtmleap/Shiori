import CoreText
import ShioriCore
import SwiftUI
import UIKit

/// Horizontal-writing (横書き) text chapter in SwiftUI, used inline by the Webtoon reader.
/// Vertical writing is rendered by `TextChapterView` instead.
struct ReflowableTextView: View {
    let title: String?
    let text: String
    let style: TextReadingStyle
    let palette: TextChapterPalette
    /// `false` when hosted inside another vertical scroll view (Webtoon): the text then takes its full height instead
    /// of scrolling in a nested, clipped viewport.
    var isScrollable = true
    let onCenterTap: () -> Void
    var rubyAnnotations: [EPUBRubyAnnotation] = []
    var layoutOptions: TextLayoutOptions = .init()

    var body: some View {
        Group {
            if isScrollable {
                ScrollView { content }
            } else {
                content
            }
        }
        .background(Color(uiColor: palette.background))
        .foregroundStyle(Color(uiColor: palette.foreground))
        .contentShape(Rectangle())
        .onTapGesture {
            onCenterTap()
        }
    }

    private var bodySize: CGFloat {
        CGFloat(TextReadingStyle.clampedSize(style.size))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: bodySize) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(Font(TextChapterFonts.uiFont(for: style.font, size: bodySize * 1.3)).bold())
                    .padding(.bottom, bodySize * 0.4)
            }
            // SwiftUI's `Text` can neither set ruby nor tell which word was touched.
            CoreTextRubyTextView(
                text: text, rubyAnnotations: rubyAnnotations, style: style, lineSpacing: layoutOptions.lineSpacing,
                color: palette.foreground,
            )
        }
        .padding(24 * layoutOptions.margin.paddingScale)
        .frame(maxWidth: 700 * layoutOptions.margin.measureScale, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - CoreText blocks

/// Horizontal text, with or without ruby, typeset by CoreText like the paged reader.
///
/// The chapter is cut at paragraph ends into blocks. Every block reserves its measured height, so the height of the
/// cell is stable, but only blocks near the screen are drawn: a whole chapter would not fit in one layer.
struct CoreTextRubyTextView: View {
    let text: String
    let rubyAnnotations: [EPUBRubyAnnotation]
    let style: TextReadingStyle
    var lineSpacing: TextLineSpacingPreset = .standard
    let color: UIColor

    @State private var width: CGFloat = 0
    @State private var cache = RubyBlockCache()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: 0)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    if abs(newWidth - width) > 0.5 {
                        width = newWidth
                    }
                }
            if width > 0 {
                ForEach(cache.blocks(
                    text: text, ruby: rubyAnnotations, style: style, lineSpacing: lineSpacing, width: width,
                )) { block in
                    RubyBlockRow(block: block, color: color)
                }
            }
        }
    }
}

struct RubyTextBlock: Identifiable {
    let id: Int
    let attributed: NSAttributedString
    let height: CGFloat
    /// Room around the block for ruby that reaches above its first line.
    let overdraw: CGFloat
}

/// Blocks of one chapter at one width, kept so that scrolling never measures again.
@MainActor
final class RubyBlockCache {
    private struct Key: Equatable {
        let text: String
        let ruby: [EPUBRubyAnnotation]
        let style: TextReadingStyle
        let lineSpacing: TextLineSpacingPreset
        let width: CGFloat
    }

    /// Small enough that one block's layer stays well inside the texture limit.
    private static let blockLength = 800
    private var key: Key?
    private var cached: [RubyTextBlock] = []

    func blocks(
        text: String, ruby: [EPUBRubyAnnotation], style: TextReadingStyle,
        lineSpacing: TextLineSpacingPreset = .standard, width: CGFloat,
    ) -> [RubyTextBlock] {
        let next = Key(text: text, ruby: ruby, style: style, lineSpacing: lineSpacing, width: width)
        if next == key {
            return cached
        }
        key = next
        let content = TextChapterContent(title: nil, body: text, rubyAnnotations: ruby)
        var horizontal = style
        horizontal.vertical = false
        let size = CGFloat(TextReadingStyle.clampedSize(style.size))
        cached = Self.ranges(of: content.text).enumerated().compactMap { index, range in
            guard let attributed = try? TextPageTypography.attributedString(
                for: content, range: range, style: horizontal, lineSpacing: lineSpacing, checkCancellation: false,
            ) else { return nil }
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let limit = CGSize(width: width, height: .greatestFiniteMagnitude)
            let fitted = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(), nil, limit, nil)
            return RubyTextBlock(id: index, attributed: attributed, height: ceil(fitted.height), overdraw: size)
        }
        return cached
    }

    /// Consecutive ranges ending at a line break; only a paragraph longer than four blocks is cut inside.
    static func ranges(of text: String) -> [NSRange] {
        let string = text as NSString
        var result: [NSRange] = []
        var start = 0
        while start < string.length {
            var end = min(start + blockLength, string.length)
            if end < string.length {
                let search = NSRange(location: end - 1, length: min(blockLength * 3, string.length - end + 1))
                let newline = string.range(of: "\n", options: [], range: search)
                end = newline.location == NSNotFound
                    ? NSMaxRange(string.rangeOfComposedCharacterSequence(at: NSMaxRange(search) - 1))
                    : NSMaxRange(newline)
            }
            result.append(NSRange(location: start, length: end - start))
            start = end
        }
        return result
    }
}

private struct RubyBlockRow: View {
    let block: RubyTextBlock
    let color: UIColor

    var body: some View {
        Color.clear
            .frame(height: block.height)
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { geometry in
                    let screen = geometry.bounds(of: .scrollView)
                    // One screen of margin on either side; without a scroll view everything is drawn.
                    let isNear = screen.map { $0.maxY > -$0.height && $0.minY < geometry.size.height + $0.height }
                    if isNear ?? true {
                        RubyBlockDrawing(block: block, color: color)
                            .padding(.vertical, -block.overdraw)
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(block.attributed.string)
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct RubyBlockDrawing: UIViewRepresentable {
    let block: RubyTextBlock
    let color: UIColor

    func makeUIView(context: Context) -> RubyBlockView {
        RubyBlockView()
    }

    func updateUIView(_ view: RubyBlockView, context: Context) {
        view.configure(block: block, color: color)
    }
}

private final class RubyBlockView: UIView {
    private var block: RubyTextBlock?
    private var color: UIColor = .label
    private lazy var lookUp = TextLookUpInteraction(view: self) { [weak self] in self?.word(at: $0) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        _ = lookUp
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(block: RubyTextBlock, color: UIColor) {
        guard block.attributed !== self.block?.attributed || color != self.color else { return }
        if block.attributed !== self.block?.attributed {
            lookUp.cancel()
        }
        self.block = block
        self.color = color
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let block, let context = UIGraphicsGetCurrentContext() else { return }
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(color.cgColor)
        CTFrameDraw(makeFrame(of: block), context)
    }

    private func makeFrame(of block: RubyTextBlock) -> CTFrame {
        // Lines flow from the top; the spare height below only keeps the last one from being dropped.
        let height = block.height + block.overdraw
        let path = CGRect(x: 0, y: bounds.height - block.overdraw - height, width: bounds.width, height: height)
        let framesetter = CTFramesetterCreateWithAttributedString(block.attributed)
        return CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: path, transform: nil), nil)
    }

    /// The room for ruby overlaps the neighbouring blocks, whose text is touched there.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let block else { return false }
        return bounds.insetBy(dx: 0, dy: block.overdraw).contains(point)
    }

    private func word(at point: CGPoint) -> TextLookUpInteraction.Word? {
        guard let block,
              let hit = TextFrameHit(
                  frame: makeFrame(of: block), point: CGPoint(x: point.x, y: bounds.height - point.y), vertical: false,
              ), let range = TextWordLocator.wordRange(in: block.attributed.string, at: hit.index) else { return nil }
        let area = hit.rect(of: range)
        return TextLookUpInteraction.Word(
            text: (block.attributed.string as NSString).substring(with: range),
            rect: CGRect(x: area.minX, y: bounds.height - area.maxY, width: area.width, height: area.height),
        )
    }
}
