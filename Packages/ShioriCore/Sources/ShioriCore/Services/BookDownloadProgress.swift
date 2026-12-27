import Foundation
import Observation

/// Per-book observable download state. A SwiftUI view that reads `progress.state` is invalidated only
/// when *this* book's download state changes — never by other books' progress ticks.
@Observable
@MainActor
public final class BookDownloadProgress: Identifiable {
    public let id: String
    public internal(set) var state: DownloadState
    /// Message of the last failed download attempt. Kept separately from `state` so a failed re-download can stay
    /// `.downloaded` (the old file is still readable) while the UI surfaces the error.
    public internal(set) var lastErrorMessage: String?

    public init(bookId: String, state: DownloadState = .notDownloaded) {
        id = bookId
        self.state = state
    }

    public var bookId: String {
        id
    }

    public var fraction: Double {
        switch state {
            case let .downloading(progress): progress
            case .downloaded: 1.0
            default: 0.0
        }
    }

    public var isDownloading: Bool {
        if case .downloading = state {
            return true
        }
        return false
    }

    /// Assigns only when the value actually changes (avoids spurious Observation notifications).
    func set(_ newState: DownloadState) {
        if state != newState {
            state = newState
        }
    }
}
