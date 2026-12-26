import ShioriCore
import SwiftUI

/// Pure scrubbing rules: dragging only moves the preview, and the page jumps once on release.
enum ReaderScrubbing {
    enum Change: Equatable {
        /// Turn to the page now.
        case jump(Int)
        /// Only move the preview card.
        case preview(Int)
        case ignore
    }

    static func change(to target: Int, isScrubbing: Bool, previewPage: Int) -> Change {
        // Non-drag adjustments (e.g. VoiceOver increment) apply immediately.
        guard isScrubbing else { return .jump(target) }
        return target == previewPage ? .ignore : .preview(target)
    }

    /// Page to jump to when the drag ends; `nil` when it ended on the page already shown.
    static func commitTarget(previewPage: Int, currentPage: Int) -> Int? {
        previewPage == currentPage ? nil : previewPage
    }

    /// Page under a touch at `x` on a strip of `width`; right-to-left books start at the right edge.
    static func pageIndex(atX x: CGFloat, width: CGFloat, pageCount: Int, direction: ReadingDirection) -> Int {
        guard pageCount > 1 else { return 0 }
        let clamped = min(max(x / max(width, 1), 0), 1)
        let logical = direction == .rtl ? (1.0 - clamped) : clamped
        return min(max(Int((logical * CGFloat(pageCount - 1)).rounded()), 0), pageCount - 1)
    }
}
