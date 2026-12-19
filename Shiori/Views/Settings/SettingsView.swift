import LicenseList
import QuantumLeap
import ShioriCore
import SwiftUI

struct SettingsView: View {
    var onOpenBook: (MangaItem, Int?) -> Void = { _, _ in }

    @Environment(JellyfinClient.self) private var jellyfinClient
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(AppLockManager.self) private var lockManager

    @State private var showingConnectionSheet = false
    @State private var showingSignOutConfirm = false
    @State private var showingClearCacheConfirm = false
    @State private var showingOptimizePicker = false
    @State private var toastMessage: String?
    @State private var toastIsError = false
    @State private var toastDismissTask: Task<Void, Never>?

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    /// Cached byte total (no disk I/O in `body`); refreshed asynchronously by `.task`.
    private var formattedDownloadedSize: String {
        Self.byteFormatter.string(fromByteCount: downloadManager.downloadedBytes)
    }

    private func settingsLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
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
        @Bindable var settingsStore = settingsStore
        NavigationStack {
            Form {
                // 1. Jellyfin
                Section {
                    if jellyfinClient.session != nil {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Text("接続済み")
                                    .foregroundStyle(.secondary)
                            }
                        } label: {
                            Label {
                                Text("ステータス")
                            } icon: {
                                JellyfinLogoView(size: 21)
                                    .frame(width: 24, height: 24)
                            }
                        }
                        .shioriCardRow(appearance)

                        Button {
                            Task {
                                await libraryStore.syncBooksFromJellyfin()
                                if let msg = catalog.lastSyncMessage {
                                    showToast(msg, isError: catalog.lastSyncFailed)
                                }
                            }
                        } label: {
                            HStack {
                                settingsLabel("今すぐ同期", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if catalog.isSyncingJellyfin {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(catalog.isSyncingJellyfin)
                        .shioriCardRow(appearance)
                    } else {
                        LabeledContent {
                            Text("未接続")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label {
                                Text("ステータス")
                            } icon: {
                                JellyfinLogoView(size: 21)
                                    .frame(width: 24, height: 24)
                            }
                        }
                        .shioriCardRow(appearance)

                        Button {
                            showingConnectionSheet = true
                        } label: {
                            settingsLabel("サーバーに接続", systemImage: "link")
                        }
                        .shioriCardRow(appearance)
                    }
                } header: {
                    Text("Jellyfin")
                }

                // 2. Bookshelf Appearance & Layout
                Section {
                    Picker("テーマ", selection: $settingsStore.shelfAppearance) {
                        ForEach(ShelfAppearance.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("表示形式", selection: $settingsStore.shelfLayout) {
                        ForEach(ShelfLayout.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .shioriCardRow(appearance)

                    Toggle("シリーズまとめ", isOn: $settingsStore.stackSeriesOnShelf)
                        .shioriCardRow(appearance)
                } header: {
                    Text("本棚")
                }

                // 3. Default Reader Settings
                Section {
                    Picker("操作モード", selection: Binding(
                        get: { settingsStore.settings.interactionMode },
                        set: { newMode in
                            settingsStore.settings.interactionMode = newMode
                            settingsStore.settings.transitionStyle = newMode.recommendedTransition
                        }
                    )) {
                        ForEach(ReaderInteractionMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("綴じ方向", selection: $settingsStore.settings.readingDirection) {
                        ForEach(ReadingDirection.allCases) { dir in
                            Text(dir.label).tag(dir)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("表示モード", selection: $settingsStore.settings.layoutMode) {
                        ForEach(ReaderLayoutMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("ページめくり", selection: $settingsStore.settings.transitionStyle) {
                        ForEach(PageTransitionStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("見開き", selection: $settingsStore.settings.spreadMode) {
                        ForEach(SpreadMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Toggle("表紙単独", isOn: $settingsStore.settings.singleCoverPage)
                        .shioriCardRow(appearance)
                    Toggle("余白カット", isOn: $settingsStore.settings.marginCropEnabled)
                        .shioriCardRow(appearance)
                    Toggle("スリープ防止", isOn: $settingsStore.settings.keepScreenAwake)
                        .shioriCardRow(appearance)
                    Toggle("タップでページ送り", isOn: $settingsStore.settings.tapZonesEnabled)
                        .shioriCardRow(appearance)
                } header: {
                    Text("リーダー")
                }

                // 4. Privacy & Biometric App Lock
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { lockManager.isLockEnabled },
                            set: { newValue in
                                Task {
                                    let succeeded = await lockManager.setLockEnabled(newValue)
                                    if !succeeded, let error = lockManager.lastAuthError {
                                        showToast(error, isError: true)
                                    }
                                }
                            }
                        )
                    ) {
                        settingsLabel(
                            "\(lockManager.biometricTypeName) でロック解除",
                            systemImage: lockManager.biometricIconName
                        )
                    }
                    .disabled(lockManager.isAuthenticating)
                    .shioriCardRow(appearance)
                } header: {
                    Text("プライバシー")
                } footer: {
                    Text("バックグラウンド移行時にアプリをロックし、再開時に\(lockManager.biometricTypeName)で認証します。")
                }

                // 5. Storage & Cache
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
                            libraryStore.cancelDownloadOptimization()
                        } else {
                            showingOptimizePicker = true
                        }
                    } label: {
                        HStack(spacing: 8) {
                            settingsLabel(
                                libraryStore.isOptimizingDownloads ? "最適化を中止" : "保存済みを最適化",
                                systemImage: "sparkles"
                            )
                            .lineLimit(1)
                            .layoutPriority(1)
                            Spacer(minLength: 8)
                            if libraryStore.isOptimizingDownloads {
                                HStack(spacing: 8) {
                                    Text("\(libraryStore.optimizationCompletedCount) / \(libraryStore.optimizationTotalCount)")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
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
                    Text("端末の画面解像度に合わせて画像を HEIC 最適化し、保存容量を大幅に節約します。変換済みの書籍は自動的にスキップされます。")
                }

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
            .overlay(alignment: .bottom) {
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
            .sheet(isPresented: $showingConnectionSheet) {
                ServerConnectionView()
            }
            .confirmationDialog("ログアウトしますか？", isPresented: $showingSignOutConfirm, titleVisibility: .visible) {
                Button("ログアウト", role: .destructive) {
                    jellyfinClient.signOut()
                }
                Button("キャンセル", role: .cancel) {}
            }
            .confirmationDialog("保存済みを最適化", isPresented: $showingOptimizePicker, titleVisibility: .visible) {
                ForEach([DownloadQuality.high, .compact, .ultraCompact]) { quality in
                    let count = libraryStore.optimizableBookCount(for: quality)
                    Button(quality.label) {
                        runBatchOptimization(quality: quality)
                    }
                    .disabled(count == 0)
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("まだこの画質で最適化されていない保存済み書籍を端末解像度に合わせて変換します。")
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

    private func runBatchOptimization(quality: DownloadQuality) {
        Task {
            let summary = await libraryStore.optimizeDownloadedBooks(quality: quality)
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

    private func showToast(_ message: String, isError: Bool = false) {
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
