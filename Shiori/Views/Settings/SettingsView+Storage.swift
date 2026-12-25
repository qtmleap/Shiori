import LicenseList
import QuantumLeap
import ShioriCore
import SwiftUI

enum ShioriSupportLinks {
    static let privacyPolicyURL = URL(string: "https://qleap.jp/shiori/privacy")!
    static let supportURL = URL(string: "https://github.com/qtmleap/Shiori/issues")!
}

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
                        systemImage: "sparkles",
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
        } else if hasRetainedOfflineLibrary {
            Section {
                Button(role: .destructive) {
                    showingDeleteOfflineConfirm = true
                } label: {
                    Text("オフラインの蔵書を削除")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                }
                .shioriCardRow(appearance)
            }
        }
    }

    /// While signed out, the only remote books still shown are the ones kept by "sign out and keep downloads".
    private var hasRetainedOfflineLibrary: Bool {
        accountErasureFailed || catalog.books.contains { $0.source == .jellyfin }
    }

    /// Version, legal and support links, and licenses in one section.
    var licenseRow: some View {
        QuantumLeap.Version {
            Link("プライバシーポリシー", destination: ShioriSupportLinks.privacyPolicyURL)
            Link("サポート", destination: ShioriSupportLinks.supportURL)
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

    func runBatchOptimization(quality: DownloadQuality) {
        showingOptimizationSheet = true
        Task {
            let summary = await libraryStore.optimizeDownloadedBooks(quality: quality)
            guard !showingOptimizationSheet else { return }
            if summary.wasCancelled {
                toastCenter.show(String(localized: "最適化を中止しました（\(summary.optimizedCount) 冊完了）"))
            } else if summary.optimizedCount == 0 {
                toastCenter.show(String(localized: "すべての保存済み書籍は最適化済みです"))
            } else if summary.savedBytes > 0 {
                let savedText = ByteSizeText.total(summary.savedBytes)
                toastCenter.show(String(localized: "\(summary.optimizedCount) 冊を最適化しました（\(savedText) 節約）"))
            } else {
                toastCenter.show(String(localized: "\(summary.optimizedCount) 冊を最適化済みとして記録しました"))
            }
        }
    }
}
