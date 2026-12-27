import CoreText
import UIKit

/// Finds the word at a position of a chapter.
enum TextWordLocator {
    /// Text around the position given to the tokenizer; a chapter can be one paragraph of 100,000 characters.
    private static let context = 128

    /// UTF-16 range of the word containing `index`; `nil` on punctuation, spaces and outside the text.
    static func wordRange(in text: String, at index: Int) -> NSRange? {
        let string = text as NSString
        guard index >= 0, index < string.length else { return nil }
        let start = max(index - context, 0)
        let window = string.rangeOfComposedCharacterSequences(
            for: NSRange(location: start, length: min(index + context, string.length) - start),
        )
        let part = string.substring(with: window)
        let tokenizer = CFStringTokenizerCreate(
            nil, part as CFString, CFRange(location: 0, length: window.length),
            kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale,
        )
        guard !CFStringTokenizerGoToTokenAtIndex(tokenizer, index - window.location).isEmpty else { return nil }
        let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        guard token.location != kCFNotFound, token.length > 0 else { return nil }
        let word = NSRange(location: token.location, length: token.length)
        let hasLetters = (part as NSString).rangeOfCharacter(from: .alphanumerics, options: [], range: word)
        guard hasLetters.location != NSNotFound else { return nil }
        return NSRange(location: window.location + word.location, length: word.length)
    }
}

/// A character of a CoreText frame, found by position.
struct TextFrameHit {
    /// UTF-16 index in the string the frame was made from.
    let index: Int
    private let line: CTLine
    private let origin: CGPoint
    private let vertical: Bool

    private struct Candidate {
        let line: CTLine
        let origin: CGPoint
        let along: CGFloat
        let distance: CGFloat
    }

    /// `point` is in the coordinates of the frame's path (origin at the bottom left).
    init?(frame: CTFrame, point: CGPoint, vertical: Bool) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return nil }
        let bounds = CTFrameGetPath(frame).boundingBoxOfPath
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        var best: Candidate?
        for (line, relativeOrigin) in zip(lines, origins) {
            let origin = CGPoint(x: bounds.minX + relativeOrigin.x, y: bounds.minY + relativeOrigin.y)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let length = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            // Columns run down from their origin, lines run right.
            let along = vertical ? origin.y - point.y : point.x - origin.x
            let across = vertical ? point.x - origin.x : point.y - origin.y
            // A finger between two lines means the nearer one.
            let distance = max(-descent - across, across - ascent, 0)
            guard along >= 0, along < length, distance <= (ascent + descent) / 2, distance < best?.distance ?? .infinity
            else { continue }
            best = Candidate(line: line, origin: origin, along: along, distance: distance)
        }
        guard let best, let index = Self.characterIndex(in: best.line, at: best.along) else { return nil }
        self.index = index
        line = best.line
        origin = best.origin
        self.vertical = vertical
    }

    /// CoreText answers with the nearest gap between characters, which can be the one after the character touched.
    private static func characterIndex(in line: CTLine, at offset: CGFloat) -> Int? {
        let range = CTLineGetStringRange(line)
        var index = CTLineGetStringIndexForPosition(line, CGPoint(x: offset, y: 0))
        guard index != kCFNotFound else { return nil }
        index = min(index, range.location + range.length - 1)
        while index > range.location, CTLineGetOffsetForStringIndex(line, index, nil) > offset {
            index -= 1
        }
        return index
    }

    /// Area of the part of `range` on the line that was hit, in the coordinates of the frame's path.
    func rect(of range: NSRange) -> CGRect {
        let lineRange = CTLineGetStringRange(line)
        let first = max(range.location, lineRange.location)
        let last = min(NSMaxRange(range), lineRange.location + lineRange.length)
        let start = CTLineGetOffsetForStringIndex(line, first, nil)
        let end = CTLineGetOffsetForStringIndex(line, last, nil)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return vertical
            ? CGRect(x: origin.x - descent, y: origin.y - end, width: ascent + descent, height: end - start)
            : CGRect(x: origin.x + start, y: origin.y - descent, width: end - start, height: ascent + descent)
    }
}

/// Long press on text drawn by CoreText: marks the word under the finger and offers its definition or a copy.
@MainActor
final class TextLookUpInteraction: NSObject, @preconcurrency UIEditMenuInteractionDelegate {
    struct Word {
        let text: String
        /// Where the word is in the view.
        let rect: CGRect
    }

    private weak static var lastDefinition: UIReferenceLibraryViewController?

    /// The definition on screen, if any.
    static var presentedDefinition: UIReferenceLibraryViewController? {
        lastDefinition?.presentingViewController == nil ? nil : lastDefinition
    }

    let longPress = UILongPressGestureRecognizer()
    private weak var view: UIView?
    private let wordAt: (CGPoint) -> Word?
    private lazy var menu = UIEditMenuInteraction(delegate: self)
    private var word: Word?
    /// Identifies the menu of `word`: an older one can report its end after a new one was opened.
    private var menuID: UUID?
    private var highlight: UIView?
    private var menuClosedAt: CFTimeInterval = -.infinity

    init(view: UIView, wordAt: @escaping (CGPoint) -> Word?) {
        self.view = view
        self.wordAt = wordAt
        super.init()
        view.addInteraction(menu)
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))
        view.addGestureRecognizer(longPress)
    }

    /// The touch that closes the menu is not a page turn.
    var consumesTap: Bool {
        word != nil || CACurrentMediaTime() - menuClosedAt < 0.3
    }

    /// The text under the menu changed.
    func cancel() {
        guard word != nil else { return }
        menu.dismissMenu()
        clear()
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let view, let word = wordAt(gesture.location(in: view)) else { return }
        clear()
        self.word = word
        let mark = UIView(frame: word.rect.insetBy(dx: -1, dy: -1))
        mark.backgroundColor = view.tintColor.withAlphaComponent(0.25)
        mark.layer.cornerRadius = 3
        mark.isUserInteractionEnabled = false
        view.addSubview(mark)
        highlight = mark
        UISelectionFeedbackGenerator().selectionChanged()
        let id = UUID()
        menuID = id
        let source = CGPoint(x: word.rect.midX, y: word.rect.minY)
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: id as NSUUID, sourcePoint: source))
    }

    private func clear() {
        word = nil
        highlight?.removeFromSuperview()
        highlight = nil
    }

    private func define(_ term: String) {
        guard let window = view?.window, var presenter = window.rootViewController else { return }
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        let definition = UIReferenceLibraryViewController(term: term)
        Self.lastDefinition = definition
        presenter.present(definition, animated: true)
    }

    // MARK: UIEditMenuInteractionDelegate

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement],
    ) -> UIMenu? {
        guard let term = word?.text else { return nil }
        return UIMenu(children: [
            UIAction(title: String(localized: "調べる")) { [weak self] _ in self?.define(term) },
            UIAction(title: String(localized: "コピー")) { _ in UIPasteboard.general.string = term },
        ])
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration,
    ) -> CGRect {
        word?.rect ?? .null
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating,
    ) {
        guard configuration.identifier as? UUID == menuID else { return }
        menuClosedAt = CACurrentMediaTime()
        clear()
    }
}
