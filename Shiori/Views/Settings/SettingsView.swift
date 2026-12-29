import QuantumLeapUI
import ShioriCore
import SwiftUI

struct SettingsView: View {
    var onOpenBook: (MangaItem, Int?) -> Void = { _, _ in }

    @Environment(JellyfinClient.self) var jellyfinClient
    @Environment(LibraryStore.self) var libraryStore
    @Environment(CatalogStore.self) var catalog
    @Environment(SettingsStore.self) var settingsStore
    @Environment(DownloadManager.self) var downloadManager
    @Environment(AppLockManager.self) var lockManager
    @Environment(AppToastCenter.self) var toastCenter
    @Environment(TipJarStore.self) var tipJarStore

    @State var showingConnectionSheet = false
    @State var showingSignOutConfirm = false
    @State var showingClearCacheConfirm = false
    @State var showingOptimizePicker = false
    @State var showingOptimizationSheet = false
    @State var showingDeleteOfflineConfirm = false
    /// Books left behind by a failed erasure are hidden, so the delete button has to stay for a retry.
    @State var accountErasureFailed = false
    @State var isRetryingSave = false
    @State var appIconController = AppIconController()
    @Environment(\.scenePhase) private var scenePhase

    var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    /// Cached byte total (no disk I/O in `body`); refreshed asynchronously by `.task`.
    var formattedDownloadedSize: String {
        ByteSizeText.total(downloadManager.downloadedBytes)
    }

    func settingsLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.body)
                .imageScale(.medium)
                .frame(minWidth: 24, minHeight: 24)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                persistenceSection
                jellyfinSection
                appearanceSection
                readerSection
                privacySection
                storageSection
                supporterSection
                signOutSection
                licenseRow
            }
            .shioriReadableScrollWidth(maxWidth: ShioriLayout.readableMaxWidth)
            .navigationTitle("設定")
            .shioriScreenStyle(appearance)
            .onChange(of: settingsStore.settings) { _, _ in
                libraryStore.saveSettings()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    appIconController.refresh()
                }
            }
            .task {
                // P1-1: re-scan sizes off the main thread instead of stat-ing files during `body`.
                downloadManager.refreshLocalFileIndex()
            }
            .tipJarPreload(tipJarStore)
            .sheet(isPresented: $showingConnectionSheet) {
                ServerConnectionView(onComplete: { showingConnectionSheet = false })
            }
            .sheet(isPresented: $showingOptimizationSheet) {
                OptimizationProgressSheet(appearance: appearance)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .confirmationDialog("ログアウトしますか？", isPresented: $showingSignOutConfirm, titleVisibility: .visible) {
                Button("ログアウトしてリモート蔵書を削除", role: .destructive) {
                    signOutAndClearLibrary()
                }
                .accessibilityIdentifier("settings.signOut.deleteRemote")
                Button("ログアウト（ダウンロード済みを残す）") {
                    libraryStore.signOutKeepingDownloads()
                }
                .accessibilityIdentifier("settings.signOut.keepDownloads")
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("「ログアウトしてリモート蔵書を削除」を選ぶと、このアカウントのダウンロード済み書籍、しおり・メモ、読書履歴、未同期の変更がこの端末から完全に削除されます。この操作は取り消せません。")
            }
            .confirmationDialog(
                "オフラインの蔵書を削除しますか？", isPresented: $showingDeleteOfflineConfirm, titleVisibility: .visible,
            ) {
                Button("蔵書を削除", role: .destructive) {
                    signOutAndClearLibrary()
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("ログアウト前のアカウントの書籍、ダウンロード、しおり、読書履歴がこの端末から削除されます。この操作は取り消せません。")
            }
            .confirmationDialog("保存済みを最適化", isPresented: $showingOptimizePicker, titleVisibility: .visible) {
                ForEach([DownloadQuality.high, .standard, .compact, .ultraCompact]) { quality in
                    let count = libraryStore.optimizableBookCount(for: quality)
                    Button(quality.label) {
                        runBatchOptimization(quality: quality)
                    }
                    .disabled(count == 0)
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("未最適化の書籍を HEIC 圧縮します。")
            }
            .confirmationDialog("キャッシュを削除しますか？", isPresented: $showingClearCacheConfirm, titleVisibility: .visible) {
                Button("キャッシュを削除", role: .destructive) {
                    CoverImageCache.shared.clearAll()
                    ImageProcessor.shared.clearCache()
                    EPUBParser.clearDocumentCache()
                    BookmarkThumbnailCache.clearAll()
                    toastCenter.show(String(localized: "キャッシュを削除しました"))
                }
                Button("キャンセル", role: .cancel) {}
            }
        }
    }

    private func signOutAndClearLibrary() {
        Task {
            do {
                try await libraryStore.signOutAndClearRemoteAccountData()
                accountErasureFailed = false
            } catch {
                accountErasureFailed = true
                toastCenter.show(error.localizedDescription, isError: true)
            }
        }
    }
}
