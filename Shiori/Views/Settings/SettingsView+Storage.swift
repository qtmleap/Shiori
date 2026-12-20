import LicenseList
import QuantumLeap
import ShioriCore
import SwiftUI

extension SettingsView {
    @ViewBuilder
    var storageSection: some View {
        @Bindable var settingsStore = settingsStore
        Section {
            Picker(selection: $settingsStore.settings.downloadQuality) {
                ForEach(DownloadQuality.allCases) { quality in
                    Text(quality.label).tag(quality)
                }
            } label: {
                settingsLabel("ダウンロード時の画質", systemImage: "photo.stack")
            }
            .shioriCardRow(appearance)

            Button {
                if libraryStore.isOptimizingDownloads {
                    showingOptimizationSheet = true
                } else {
                    showingOptimizePicker = true
                }
            } label: {
                HStack(spacing: 8) {
                    settingsLabel(
                        libraryStore.isOptimizingDownloads ? "最適化中..." : "保存済みを最適化",
                        systemImage: "sparkles"
                    )
                    .lineLimit(1)
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    if libraryStore.isOptimizingDownloads {
                        HStack(spacing: 8) {
                            Text("\(libraryStore.optimizationCompletedCount) / \(libraryStore.optimizationTotalCount)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            ProgressView()
                        }
                    } else {
                        let unoptimized = libraryStore.unoptimizedDownloadedBookCount
                        if downloadManager.downloadedBytes == 0 {
                            Text("対象なし")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if unoptimized > 0 {
                            Text("未最適化 \(unoptimized) 冊")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("最適化済み")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .disabled(!libraryStore.isOptimizingDownloads && downloadManager.downloadedBytes == 0)
            .shioriCardRow(appearance)

            NavigationLink {
                DownloadsView(onOpenBook: onOpenBook)
            } label: {
                HStack {
                    settingsLabel("ダウンロード済み", systemImage: "internaldrive")
                    Spacer()
                    Text(formattedDownloadedSize)
                        .foregroundStyle(.secondary)
                }
            }
            .shioriCardRow(appearance)

            Button(role: .destructive) {
                showingClearCacheConfirm = true
            } label: {
                settingsLabel("キャッシュ削除", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .shioriCardRow(appearance)
        } header: {
            Text("ストレージ")
        } footer: {
            Text("「高画質」は元解像度のまま、「標準」〜「超軽量」は端末解像度 100% に合わせて HEIC 圧縮します。変換済みの書籍は自動的にスキップされます。")
        }
    }

    @ViewBuilder
    var signOutSection: some View {
        if jellyfinClient.session != nil {
            Section {
                Button(role: .destructive) {
                    showingSignOutConfirm = true
                } label: {
                    Text("ログアウト")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                }
                .shioriCardRow(appearance)
            }
        }
    }

    @ViewBuilder
    var licenseRow: some View {
        QuantumLeap.Version {
            NavigationLink {
                LicenseListView()
                    .licenseViewStyle(.withRepositoryAnchorLink)
                    .navigationTitle("ライセンス")
            } label: {
                Text("ライセンス")
            }
        }
        .shioriCardRow(appearance)
    }

    @ViewBuilder
    var toastOverlay: some View {
        if let toastMessage {
            HStack(spacing: 8) {
                Image(systemName: toastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(toastIsError ? Color.orange : Color.green)
                Text(toastMessage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }

    func runBatchOptimization(quality: DownloadQuality) {
        showingOptimizationSheet = true
        Task {
            let summary = await libraryStore.optimizeDownloadedBooks(quality: quality)
            guard !showingOptimizationSheet else { return }
            if summary.wasCancelled {
                showToast(String(localized: "最適化を中止しました（\(summary.optimizedCount) 冊完了）"))
            } else if summary.optimizedCount == 0 {
                showToast(String(localized: "すべての保存済み書籍は最適化済みです"))
            } else if summary.savedBytes > 0 {
                let savedText = Self.byteFormatter.string(fromByteCount: summary.savedBytes)
                showToast(String(localized: "\(summary.optimizedCount) 冊を最適化しました（\(savedText) 節約）"))
            } else {
                showToast(String(localized: "\(summary.optimizedCount) 冊を最適化済みとして記録しました"))
            }
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastDismissTask?.cancel()
        toastIsError = isError
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            toastMessage = message
        }
        let duration: Double = isError ? 3.5 : 2.2
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) {
                    toastMessage = nil
                }
            }
        }
    }
}
