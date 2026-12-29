import ShioriCore
import SwiftUI

struct OptimizationProgressSheet: View {
    let appearance: ShelfAppearance

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dismiss) private var dismiss

    private func formatBytes(_ bytes: Int64) -> String {
        ByteSizeText.total(max(0, bytes))
    }

    private var activeBookId: String? {
        libraryStore.optimizationItems.first { item in
            if case .processing = item.status {
                return true
            }
            return false
        }?.id
    }

    private var overallSavedPercent: Int? {
        let orig = libraryStore.optimizationTotalOriginalBytes
        let saved = libraryStore.optimizationTotalSavedBytes
        guard orig > 0, saved > 0 else { return nil }
        return Int((Double(saved) / Double(orig) * 100.0).rounded())
    }

    private var presentation: OptimizationSheetPresentation {
        .make(
            phase: libraryStore.optimizationPhase,
            processedCount: libraryStore.optimizationCompletedCount,
            failedCount: libraryStore.lastOptimizationSummary?.failedCount ?? 0,
        )
    }

    private func statusTint(for phase: BatchOptimizationPhase) -> Color {
        switch phase {
            case .idle, .running, .cancelled: .secondary
            case .completed: .green
            case .failed: .orange
        }
    }

    private func statusLabel(_ presentation: OptimizationSheetPresentation) -> some View {
        HStack(spacing: 6) {
            if let symbol = presentation.statusSymbolName {
                Image(systemName: symbol)
                    .foregroundStyle(statusTint(for: presentation.phase))
                    .accessibilityHidden(true)
            }
            Text(presentation.statusSummary)
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.optimization.summary")
    }

    var body: some View {
        let presentation = presentation
        let completed = libraryStore.optimizationCompletedCount
        let total = libraryStore.optimizationTotalCount
        let fraction = libraryStore.optimizationOverallFraction

        NavigationStack {
            VStack(spacing: 0) {
                // Top overall summary card
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        if let quality = libraryStore.activeOptimizationQuality {
                            Text(quality.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        Text("\(completed) / \(total)")
                            .font(.title3.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                        Text("(\(Int((fraction * 100).rounded()))%)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: fraction)
                        .tint(Color.accentColor)

                    if libraryStore.optimizationTotalOriginalBytes > 0 {
                        let orig = libraryStore.optimizationTotalOriginalBytes
                        let saved = libraryStore.optimizationTotalSavedBytes
                        let after = max(0, orig - saved)
                        HStack(spacing: 8) {
                            Text("\(formatBytes(orig)) → \(formatBytes(after))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 8)
                            if let pct = overallSavedPercent {
                                Text("-\(pct)% · \(formatBytes(saved))")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.green)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .layoutPriority(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        }
                    }

                    if presentation.showsStatusSummary(hasSizeTotals: libraryStore.optimizationTotalOriginalBytes > 0) {
                        statusLabel(presentation)
                    }
                }
                .padding(16)
                .background(
                    ShioriPalette(appearance: appearance).surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous),
                )
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

                // Per-book list
                ScrollViewReader { proxy in
                    List {
                        ForEach(libraryStore.optimizationItems) { item in
                            OptimizationBookRow(item: item, appearance: appearance, formatBytes: formatBytes)
                                .id(item.id)
                                .shioriCardRow(appearance)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .onChange(of: activeBookId) { _, newId in
                        guard let newId else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(newId, anchor: .center)
                        }
                    }
                }
            }
            .navigationTitle(presentation.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .shioriScreenStyle(appearance)
            .toolbar {
                if presentation.isRunning {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("中止", role: .destructive) {
                            libraryStore.cancelDownloadOptimization()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(presentation.dismissButtonTitle) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("settings.optimization.dismiss")
                }
            }
        }
    }
}

struct OptimizationBookRow: View {
    let item: LibraryStore.BookOptimizationItem
    let appearance: ShelfAppearance
    let formatBytes: (Int64) -> String

    var body: some View {
        HStack(spacing: 12) {
            statusIcon
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                switch item.status {
                    case .pending:
                        HStack(spacing: 6) {
                            if item.originalBytes > 0 {
                                Text(formatBytes(item.originalBytes))
                                    .monospacedDigit()
                            }
                            Text("待機中")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    case let .processing(progress):
                        HStack(spacing: 8) {
                            ProgressView(value: progress)
                                .tint(Color.accentColor)
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 36, alignment: .trailing)
                        }

                    case let .completed(orig, opt):
                        HStack(spacing: 6) {
                            Text("\(formatBytes(orig)) → \(formatBytes(opt))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 6)
                            if let pct = item.savedPercent {
                                Text("-\(Int(pct.rounded()))%")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.green)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        }

                    case let .unchanged(bytes):
                        Text("\(formatBytes(bytes))・変更なし")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                    case .failed:
                        Text("失敗（元ファイルを維持）")
                            .font(.caption)
                            .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.status {
            case .pending:
                Image(systemName: "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.tertiary)
            case .processing:
                ProgressView()
                    .controlSize(.small)
            case .completed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.green)
            case .unchanged:
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(.orange)
        }
    }
}
