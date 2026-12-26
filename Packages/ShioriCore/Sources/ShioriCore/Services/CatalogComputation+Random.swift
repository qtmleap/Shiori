import Foundation

/// Memoized result of the last `randomSeries` request (keyed by seed / limit / snapshot generation).
struct RandomCacheEntry {
    let seed: UInt64
    let limit: Int
    let generation: Int
    let groups: [MangaSeriesGroup]
}

extension CatalogComputation {
    // MARK: Random

    /// Prefix of `seededShuffle(_:seed:)`.
    public static func randomSeries(from allGroups: [MangaSeriesGroup], seed: UInt64, limit: Int) -> [MangaSeriesGroup] {
        Array(seededShuffle(allGroups, seed: seed).prefix(limit))
    }

    /// Deterministic SplitMix64 Fisher–Yates shuffle: the same seed always gives the same order.
    public static func seededShuffle<Element>(_ items: [Element], seed: UInt64) -> [Element] {
        var shuffled = items
        guard shuffled.count > 1 else { return shuffled }
        var state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        func nextRandom() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58476D1CE4E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D049BB133111EB
            return mixed ^ (mixed >> 31)
        }
        for i in stride(from: shuffled.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            if i != j {
                shuffled.swapAt(i, j)
            }
        }
        return shuffled
    }
}
