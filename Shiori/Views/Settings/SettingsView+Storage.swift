import JellyfinSDKUI
import LicenseList
import QuantumLeap
import QuantumLeapUI
import ShioriCore
import SwiftUI

enum ShioriSupportLinks {
    static let privacyPolicyURL = URL(string: "https://qleap.jp/term/privacy_policy/")!
    static let supportURL = URL(string: "https://qleap.jp/support/")!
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
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                            ProgressView()
                        }
                    } else {
                        let unoptimized = libraryStore.unoptimizedDownloadedBookCount
                        if downloadManager.downloadedBytes == 0 {
                            Text("対象なし")
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        } else if unoptimized > 0 {
                            Text("未最適化 \(unoptimized) 冊")
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        } else {
                            Text("最適化済み")
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .disabled(!libraryStore.isOptimizingDownloads && downloadManager.downloadedBytes == 0)
            .accessibilityIdentifier("settings.optimize")
            .shioriCardRow(appearance)

            NavigationLink {
                DownloadsView(onOpenBook: onOpenBook)
            } label: {
                HStack {
                    settingsLabel("ダウンロード済み", systemImage: "internaldrive")
                    Spacer()
                    Text(formattedDownloadedSize)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .shioriCardRow(appearance)

            Button(role: .destructive) {
                showingClearCacheConfirm = true
            } label: {
                settingsLabel("キャッシュ削除", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .accessibilityIdentifier("settings.clearCache")
            .shioriCardRow(appearance)
        } header: {
            Text("ストレージ")
                .foregroundStyle(palette.secondaryText)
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
                .accessibilityIdentifier("settings.signOut.button")
                .shioriCardRow(appearance)
            }
        } else if accountErasureFailed || libraryStore.hasRetainedOfflineLibrary {
            Section {
                Button(role: .destructive) {
                    showingDeleteOfflineConfirm = true
                } label: {
                    Text("オフラインの蔵書を削除")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("settings.deleteOffline")
                .shioriCardRow(appearance)
            }
        }
    }

    /// Stays hidden while nothing is on sale, so that the row never leads to a dead end.
    /// `screenBackground` only takes a flat color, so the shelf gradient is applied to the linked screen instead.
    var supporterSection: some View {
        TipJarSettingsSection(
            store: tipJarStore,
            appName: "Shiori",
            message: Text("応援は任意です。すべての機能は無料のまま使えます。"),
            rowBackground: palette.cardRowBackground,
        ) { tipJar in
            tipJar.shioriScreenStyle(appearance)
        }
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
                    .safeAreaInset(edge: .bottom, spacing: 0) { jellyfinIconCredit }
            } label: {
                Text("ライセンス")
            }
        }
        .shioriCardRow(appearance)
    }

    /// The license of the Jellyfin icon asks for this; the list only covers the packages.
    private var jellyfinIconCredit: some View {
        Text(verbatim: JellyfinAttribution.iconCredit)
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
    }

    func runBatchOptimization(quality: DownloadQuality) {
        showingOptimizationSheet = true
        Task {
            let summary = await libraryStore.optimizeDownloadedBooks(quality: quality)
            guard !showingOptimizationSheet else { return }
            let result = OptimizationFeedback.result(
                optimized: summary.optimizedCount,
                failed: summary.failedCount,
                savedBytes: summary.savedBytes,
                wasCancelled: summary.wasCancelled,
            )
            toastCenter.show(result.message, isError: result.isError)
        }
    }
}
