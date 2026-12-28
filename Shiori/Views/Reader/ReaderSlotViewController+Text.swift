import ShioriCore
import UIKit

/// The text of one chapter page.
struct TextSlotChapter {
    let title: String?
    let body: String
    let rubyAnnotations: [EPUBRubyAnnotation]
}

extension EPUBDocument {
    /// Text of a slot holding one text chapter, `nil` for image slots.
    func textChapter(in slot: SpreadSlot) -> TextSlotChapter? {
        guard !slot.isSpread, pages.indices.contains(slot.primaryPageIndex),
              case let .text(title, body, rubyAnnotations) = pages[slot.primaryPageIndex].content else { return nil }
        return TextSlotChapter(title: title, body: body, rubyAnnotations: rubyAnnotations)
    }
}

extension ReaderSlotViewController {
    // MARK: Text chapters

    /// Text slots show one discrete page of their chapter instead of the zoomable image surfaces. Nothing scrolls, so
    /// the page view controller handles their swipes exactly like image pages.
    var isTextSlot: Bool {
        document.textChapter(in: slot) != nil
    }

    /// Where this controller sits in the book.
    var page: ReaderPageAddress {
        ReaderPageAddress(slotIndex: slotIndex, subPageIndex: textPageIndex)
    }

    /// Direction of the tap zones: text follows its writing mode, images follow the book.
    var pageDirection: ReadingDirection {
        isTextSlot ? configuration.textStyle.pageDirection : configuration.direction
    }

    /// Assigns the chapter page to show; also re-targets a live controller after a reflow.
    func showTextPage(_ index: Int, of layout: TextChapterLayout, generation: Int) {
        textLayout = layout
        textPageIndex = min(max(index, 0), layout.pageCount - 1)
        textGeneration = generation
        updateTextAppearance()
    }

    func installTextPageView() {
        let pageView = PaginatedTextPageView(frame: view.bounds)
        view.addSubview(pageView)
        textPageView = pageView
        updateTextAppearance()
    }

    /// Repaints the page with the current palette; page breaks never depend on colours. Without a layout yet (the
    /// chapter is still paginating) the slot is a blank page with a spinner.
    func updateTextAppearance() {
        guard let textPageView else { return }
        let palette = TextChapterPalette(
            darkBackground: configuration.darkBackground,
            warmth: configuration.colorAdjustment.warmth,
        )
        view.backgroundColor = palette.background
        textPageView.isHidden = textLayout == nil
        guard let textLayout else {
            spinner.startAnimating()
            return
        }
        spinner.stopAnimating()
        textPageView.configure(layout: textLayout, pageIndex: textPageIndex, palette: palette)
    }
}
