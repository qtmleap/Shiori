import ShioriCore
import SwiftUI

/// Wording and symbol of `OptimizationProgressSheet` for each phase of a batch.
///
/// Holds plain string keys so that they can be compared; views use the `LocalizedStringKey` properties.
struct OptimizationSheetPresentation: Equatable {
    let phase: BatchOptimizationPhase
    let navigationTitleKey: String
    let statusSummaryKey: String
    let statusSymbolName: String?
    let dismissButtonKey: String

    var navigationTitle: LocalizedStringKey {
        LocalizedStringKey(navigationTitleKey)
    }

    var statusSummary: LocalizedStringKey {
        LocalizedStringKey(statusSummaryKey)
    }

    var dismissButtonTitle: LocalizedStringKey {
        LocalizedStringKey(dismissButtonKey)
    }

    var isRunning: Bool {
        phase == .running
    }

    /// The size totals speak for a batch that is running or succeeded. One that was stopped or failed always says so.
    func showsStatusSummary(hasSizeTotals: Bool) -> Bool {
        switch phase {
            case .cancelled, .failed: true
            case .idle, .running, .completed: !hasSizeTotals
        }
    }

    /// - Parameters:
    ///   - processedCount: Books that were handled, including the failed ones.
    ///   - failedCount: Books that could not be optimized.
    static func make(phase: BatchOptimizationPhase, processedCount: Int, failedCount: Int) -> Self {
        switch phase {
            case .running:
                Self(
                    phase: phase,
                    navigationTitleKey: "最適化中",
                    statusSummaryKey: "画像を最適化しています...",
                    statusSymbolName: nil,
                    dismissButtonKey: "閉じる",
                )
            case .idle, .completed:
                Self(
                    phase: phase,
                    navigationTitleKey: "最適化完了",
                    statusSummaryKey: "最適化が完了しました",
                    statusSymbolName: "checkmark.circle.fill",
                    dismissButtonKey: "完了",
                )
            case .cancelled:
                Self(
                    phase: phase,
                    navigationTitleKey: "最適化を中止",
                    statusSummaryKey: "最適化を中止しました",
                    statusSymbolName: "xmark.circle.fill",
                    dismissButtonKey: "閉じる",
                )
            case .failed:
                Self(
                    phase: phase,
                    navigationTitleKey: "最適化に失敗",
                    statusSummaryKey: processedCount > failedCount
                        ? "一部の書籍を最適化できませんでした"
                        : "最適化に失敗しました",
                    statusSymbolName: "exclamationmark.triangle.fill",
                    dismissButtonKey: "閉じる",
                )
        }
    }
}
