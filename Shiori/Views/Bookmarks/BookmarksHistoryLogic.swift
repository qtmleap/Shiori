import Foundation
import ShioriCore

/// Date section of a reading-history entry.
enum HistoryDateBucket: CaseIterable, Equatable {
    case today
    case yesterday
    /// Everything else, including timestamps after today (clock changes).
    case earlier

    static func bucket(for date: Date, now: Date, calendar: Calendar) -> HistoryDateBucket {
        if calendar.isDate(date, inSameDayAs: now) {
            return .today
        }
        if let dayBefore = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: dayBefore)
        {
            return .yesterday
        }
        return .earlier
    }

    /// Non-empty sections from newest to oldest; entries keep their order.
    static func sections(
        _ entries: [ReadingHistoryEntry],
        now: Date,
        calendar: Calendar,
    ) -> [(bucket: HistoryDateBucket, entries: [ReadingHistoryEntry])] {
        let grouped = Dictionary(grouping: entries) { bucket(for: $0.readAt, now: now, calendar: calendar) }
        return allCases.compactMap { bucket in
            grouped[bucket].map { (bucket, $0) }
        }
    }

    var title: String {
        switch self {
            case .today: String(localized: "今日")
            case .yesterday: String(localized: "昨日")
            case .earlier: String(localized: "それ以前")
        }
    }
}

/// Ribbon-colour filtering of the bookmark list.
enum BookmarkColorFilter {
    /// Distinct colours in use, in palette order.
    static func usedColors(in bookmarks: [ShioriBookmark]) -> [BookmarkRibbonColor] {
        let used = Set(bookmarks.map(\.ribbonColor))
        return BookmarkRibbonColor.allCases.filter { used.contains($0) }
    }

    /// Filtering by colour only helps once two or more colours are in use.
    static func isStripVisible(usedColors: [BookmarkRibbonColor]) -> Bool {
        usedColors.count >= 2
    }

    /// The selection that still applies: cleared when the strip is hidden or the colour is no longer in use,
    /// so the list can't stay filtered without a visible way to undo it.
    static func resolvedColorFilter(
        selected: BookmarkRibbonColor?,
        available: [BookmarkRibbonColor],
    ) -> BookmarkRibbonColor? {
        guard isStripVisible(usedColors: available), let selected, available.contains(selected) else { return nil }
        return selected
    }
}
