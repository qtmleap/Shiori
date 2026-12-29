import ShioriCore

/// The "page / total" label shared by the reader HUD and the quiet footer.
enum ReaderPageLabel {
    /// The Webtoon feed only moves `currentPage`; its `currentSlot` stays where the book was opened, so it is ignored there.
    /// - Parameter scrubPreviewPage: The page under the scrubber; `nil` while not scrubbing.
    static func liveLabel(
        layoutMode: ReaderLayoutMode,
        scrubPreviewPage: Int?,
        currentPage: Int,
        currentSlot: SpreadSlot?,
        pageCount: Int,
    ) -> String {
        let total = max(pageCount, 1)
        if let scrubPreviewPage {
            return label(page: scrubPreviewPage, total: total)
        }
        if layoutMode == .paged, let currentSlot {
            return currentSlot.label(totalPages: total)
        }
        return label(page: currentPage, total: total)
    }

    private static func label(page: Int, total: Int) -> String {
        "\(min(max(page, 0), total - 1) + 1) / \(total)"
    }
}
