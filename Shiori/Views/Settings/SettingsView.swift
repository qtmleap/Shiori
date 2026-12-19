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
    @State private var showingOptimizationSheet = false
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

    private func runBatchOptimization(quality: DownloadQuality) {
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

private struct OptimizationProgressSheet: View {
    let appearance: ShelfAppearance

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dismiss) private var dismiss

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    private func formatBytes(_ bytes: Int64) -> String {
        Self.byteFormatter.string(fromByteCount: max(0, bytes))
    }

    private var activeBookId: String? {
        libraryStore.optimizationItems.first { item in
            if case .processing = item.status { return true }
            return false
        }?.id
    }

    private var overallSavedPercent: Int? {
        let orig = libraryStore.optimizationTotalOriginalBytes
        let saved = libraryStore.optimizationTotalSavedBytes
        guard orig > 0, saved > 0 else { return nil }
        return Int((Double(saved) / Double(orig) * 100.0).rounded())
    }

    var body: some View {
        let isRunning = libraryStore.isOptimizingDownloads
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
                    } else if isRunning {
                        Text("画像を最適化しています...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
                .background(ShioriPalette(appearance: appearance).surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .navigationTitle(isRunning ? "最適化中" : "最適化完了")
            .navigationBarTitleDisplayMode(.inline)
            .shioriScreenStyle(appearance)
            .toolbar {
                if isRunning {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("中止", role: .destructive) {
                            libraryStore.cancelDownloadOptimization()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("閉じる") {
                            dismiss()
                        }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完了") {
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

private struct OptimizationBookRow: View {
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

                case .processing(let progress):
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                            .tint(Color.accentColor)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 36, alignment: .trailing)
                    }

                case .completed(let orig, let opt):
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

                case .unchanged(let bytes):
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
