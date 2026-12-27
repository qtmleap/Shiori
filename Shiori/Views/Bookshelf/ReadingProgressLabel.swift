import Foundation
import ShioriCore

/// What a tile says about how far a book has been read.
///
/// A book read on another device has a completion flag or a ratio before its page count is known here, so a missing
/// page count alone never means "unread".
enum ReadingProgressLabel: Equatable {
    case completed
    /// `page` is 1-based.
    case pages(page: Int, total: Int, percent: Int)
    case percentOnly(Int)
    case unread

    @MainActor
    init(state: BookReadingState) {
        let percent = ReadingProgressMath.displayPercent(progress: state.progress, isCompleted: state.isCompleted)
        if state.isCompleted {
            self = .completed
        } else if state.totalPages > 0, !state.isUnread {
            // Also a book that was opened and left on its first page.
            self = .pages(page: state.currentPage + 1, total: state.totalPages, percent: percent)
        } else if state.progress > 0 {
            self = .percentOnly(percent)
        } else {
            self = .unread
        }
    }

    /// The one-line status of a tile.
    var text: String {
        switch self {
            case .completed: String(localized: "読了")
            case let .pages(page, total, _): "P.\(page) / \(total)"
            case let .percentOnly(percent): "\(percent)%"
            case .unread: String(localized: "未読")
        }
    }

    /// `nil` where a percentage would say nothing, or would repeat `text`.
    var trailingPercentText: String? {
        guard case let .pages(_, _, percent) = self else { return nil }
        return "\(percent)%"
    }
}
