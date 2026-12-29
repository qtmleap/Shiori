/// Where the batch optimization of downloaded books stands. The way a batch ended stays available until the next one starts.
public enum BatchOptimizationPhase: Sendable, Equatable {
    case idle
    case running
    /// Every book of the batch was handled.
    case completed
    /// Stopped by the user; the remaining books were not touched. Wins over failures that happened before.
    case cancelled
    /// The batch ran to its end, but at least one book could not be optimized.
    case failed

    public static func resolve(isRunning: Bool, summary: LibraryStore.BatchOptimizationSummary?) -> Self {
        if isRunning {
            return .running
        }
        guard let summary else { return .idle }
        if summary.wasCancelled {
            return .cancelled
        }
        return summary.failedCount > 0 ? .failed : .completed
    }
}
