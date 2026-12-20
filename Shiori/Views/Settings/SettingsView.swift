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

    @State var showingConnectionSheet = false
    @State var showingSignOutConfirm = false
    @State var showingClearCacheConfirm = false
    @State var showingOptimizePicker = false
    @State var showingOptimizationSheet = false
    @State var toastMessage: String?
    @State var toastIsError = false
    @State var toastDismissTask: Task<Void, Never>?

    var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    /// Cached byte total (no disk I/O in `body`); refreshed asynchronously by `.task`.
    var formattedDownloadedSize: String {
        Self.byteFormatter.string(fromByteCount: downloadManager.downloadedBytes)
    }

    func settingsLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .regular))
                .imageScale(.medium)
                .frame(width: 24, height: 24)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                jellyfinSection
                appearanceSection
                readerSection
                privacySection
                storageSection
                signOutSection
                licenseRow
            }
            .shioriReadableScrollWidth(maxWidth: ShioriLayout.readableMaxWidth)
            .navigationTitle("設定")
            .shioriScreenStyle(appearance)
            .onChange(of: settingsStore.settings) { _, _ in
                libraryStore.saveSettings()
            }
            .task {
                // P1-1: re-scan sizes off the main thread instead of stat-ing files during `body`.
                downloadManager.refreshLocalFileIndex()
            }
            .overlay(alignment: .bottom) { toastOverlay }
            .sheet(isPresented: $showingConnectionSheet) {
                ServerConnectionView()
            }
            .sheet(isPresented: $showingOptimizationSheet) {
                OptimizationProgressSheet(appearance: appearance)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .confirmationDialog("ログアウトしますか？", isPresented: $showingSignOutConfirm, titleVisibility: .visible) {
                Button("ログアウト", role: .destructive) {
                    jellyfinClient.signOut()
                }
                Button("キャンセル", role: .cancel) {}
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
                Text("まだこの画質で最適化されていない保存済み書籍を HEIC 圧縮します（高画質は元解像度維持、標準〜超軽量は端末解像度 100%）。")
            }
            .confirmationDialog("キャッシュを削除しますか？", isPresented: $showingClearCacheConfirm, titleVisibility: .visible) {
                Button("キャッシュを削除", role: .destructive) {
                    CoverImageCache.shared.clearAll()
                    ImageProcessor.shared.clearCache()
                    EPUBParser.clearDocumentCache()
                    BookmarkThumbnailCache.clearAll()
                    showToast(String(localized: "キャッシュを削除しました"))
                }
                Button("キャンセル", role: .cancel) {}
            }
        }
    }
}
