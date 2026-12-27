import ShioriCore

/// Keeps the grouping menu and the "stack series" setting from contradicting each other. "Series" and "None" are the two
/// positions of that setting; author, genre and year are independent of it.
enum ShelfGroupingRule {
    /// The grouping the shelf shows for the remembered menu choice.
    static func effective(stored: ShelfGrouping, stacksSeries: Bool) -> ShelfGrouping {
        switch stored {
            case .author, .genre, .year: stored
            case .series, .none: stacksSeries ? .series : .none
        }
    }

    /// The "stack series" setting after `selection` was picked in the menu.
    static func stacksSeries(afterSelecting selection: ShelfGrouping, current: Bool) -> Bool {
        switch selection {
            case .series: true
            case .none: false
            case .author, .genre, .year: current
        }
    }
}
