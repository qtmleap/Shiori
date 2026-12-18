import LicenseList
import QuantumLeap
import ShioriCore
import SwiftUI

struct SettingsView: View {
    var onOpenBook: (MangaItem, Int?) -> Void = { _, _ in }

    @EnvironmentObject private var jellyfinClient: JellyfinClient
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var lockManager: AppLockManager

    @State private var showingConnectionSheet = false
    @State private var showingPasscodeSetup = false
    @State private var showingSignOutConfirm = false
    @State private var showingClearCacheConfirm = false
    @State private var cacheClearedNotice = false

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. Jellyfin
                Section {
                    if let session = jellyfinClient.session {
                        HStack(spacing: 12) {
                            JellyfinLogoView(size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.serverName)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(session.username) • \(session.serverURL)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        .shioriCardRow(appearance)

                        Button {
                            Task { await libraryStore.syncBooksFromJellyfin() }
                        } label: {
                            HStack {
                                Label("今すぐ同期", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if libraryStore.isSyncingJellyfin {
                                    ProgressView()
                                }
                            }
                        }
                        .shioriCardRow(appearance)

                        if let msg = libraryStore.lastSyncMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .shioriCardRow(appearance)
                        }

                        Button {
                            showingConnectionSheet = true
                        } label: {
                            Label("サーバー変更", systemImage: "arrow.left.arrow.right")
                        }
                        .shioriCardRow(appearance)

                        Button(role: .destructive) {
                            showingSignOutConfirm = true
                        } label: {
                            Label("ログアウト", systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(.red)
                        }
                        .shioriCardRow(appearance)
                    } else {
                        HStack(spacing: 12) {
                            JellyfinLogoView(size: 28)
                            Text("ステータス")
                            Spacer()
                            Text("未接続")
                                .foregroundStyle(.secondary)
                        }
                        .shioriCardRow(appearance)

                        Button {
                            showingConnectionSheet = true
                        } label: {
                            Label("Quick Connect で接続", systemImage: "bolt.shield.fill")
                        }
                        .shioriCardRow(appearance)
                    }
                } header: {
                    Text("Jellyfin").textCase(nil)
                }

                // 2. Bookshelf Appearance & Layout
                Section {
                    Picker("テーマ", selection: $libraryStore.settings.shelfAppearance) {
                        ForEach(ShelfAppearance.allCases) { item in
                            Label(item.label, systemImage: item.icon).tag(item)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("表示形式", selection: $libraryStore.settings.shelfLayout) {
                        ForEach(ShelfLayout.allCases) { item in
                            Label(item.label, systemImage: item.icon).tag(item)
                        }
                    }
                    .shioriCardRow(appearance)

                    Toggle("シリーズまとめ", isOn: $libraryStore.settings.stackSeriesOnShelf)
                        .shioriCardRow(appearance)
                } header: {
                    Text("本棚").textCase(nil)
                }

                // 3. Default Reader Settings
                Section {
                    Picker("操作モード", selection: Binding(
                        get: { libraryStore.settings.interactionMode },
                        set: { newMode in
                            libraryStore.settings.interactionMode = newMode
                            libraryStore.settings.transitionStyle = newMode.recommendedTransition
                        }
                    )) {
                        ForEach(ReaderInteractionMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("綴じ方向", selection: $libraryStore.settings.readingDirection) {
                        ForEach(ReadingDirection.allCases) { dir in
                            Text(dir.label).tag(dir)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("表示モード", selection: $libraryStore.settings.layoutMode) {
                        ForEach(ReaderLayoutMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("ページめくり", selection: $libraryStore.settings.transitionStyle) {
                        ForEach(PageTransitionStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .shioriCardRow(appearance)

                    Picker("見開き", selection: $libraryStore.settings.spreadMode) {
                        ForEach(SpreadMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .shioriCardRow(appearance)

                    Toggle("表紙単独", isOn: $libraryStore.settings.singleCoverPage)
                        .shioriCardRow(appearance)
                    Toggle("余白カット", isOn: $libraryStore.settings.marginCropEnabled)
                        .shioriCardRow(appearance)
                    Toggle("スリープ防止", isOn: $libraryStore.settings.keepScreenAwake)
                        .shioriCardRow(appearance)
                    Toggle("タップでページ送り", isOn: $libraryStore.settings.tapZonesEnabled)
                        .shioriCardRow(appearance)
                } header: {
                    Text("リーダー").textCase(nil)
                }

                // 4. Privacy & Passcode Lock
                Section {
                    if lockManager.isLockEnabled {
                        HStack {
                            Label("パスコードロック", systemImage: "lock.fill")
                            Spacer()
                            Text("有効")
                                .foregroundStyle(Color.accentColor)
                        }
                        .shioriCardRow(appearance)

                        if lockManager.canUseBiometrics {
                            Toggle("\(lockManager.biometricTypeName) でロック解除", isOn: $lockManager.useBiometrics)
                                .shioriCardRow(appearance)
                        }
                        Button {
                            showingPasscodeSetup = true
                        } label: {
                            Label("パスコードを変更", systemImage: "key")
                        }
                        .shioriCardRow(appearance)
                        Button {
                            lockManager.lockIfNeeded()
                        } label: {
                            Label("今すぐロック", systemImage: "lock")
                        }
                        .shioriCardRow(appearance)
                        Button(role: .destructive) {
                            lockManager.disableLock()
                        } label: {
                            Label("ロックを解除", systemImage: "lock.open")
                                .foregroundStyle(.red)
                        }
                        .shioriCardRow(appearance)
                    } else {
                        Button {
                            showingPasscodeSetup = true
                        } label: {
                            Label("ロックを設定", systemImage: "lock.shield")
                        }
                        .shioriCardRow(appearance)
                    }
                } header: {
                    Text("プライバシー").textCase(nil)
                }

                // 5. Storage & Cache
                Section {
                    NavigationLink {
                        DownloadsView(onOpenBook: onOpenBook)
                    } label: {
                        HStack {
                            Label("ダウンロード済み", systemImage: "internaldrive")
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: downloadManager.totalDownloadedBytes(), countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .shioriCardRow(appearance)

                    Button {
                        showingClearCacheConfirm = true
                    } label: {
                        HStack {
                            Label("キャッシュ削除", systemImage: "trash")
                            Spacer()
                            if cacheClearedNotice {
                                Text("削除済み")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .shioriCardRow(appearance)
                } header: {
                    Text("ストレージ").textCase(nil)
                }

                QuantumLeap.Version {
                    NavigationLink {
                        LicenseListView()
                            .licenseViewStyle(.withRepositoryAnchorLink)
                            .navigationTitle("ライセンス")
                    } label: {
                        Label("ライセンス", systemImage: "scroll")
                    }
                }
                .shioriCardRow(appearance)
            }
            .navigationTitle("設定")
            .shioriScreenStyle(appearance)
            .onChange(of: libraryStore.settings) { _, _ in
                libraryStore.saveState()
            }
            .sheet(isPresented: $showingConnectionSheet) {
                ServerConnectionView()
            }
            .sheet(isPresented: $showingPasscodeSetup) {
                PasscodeLockView(mode: .setup { code in
                    lockManager.setPasscode(code)
                })
            }
            .confirmationDialog("ログアウトしますか？", isPresented: $showingSignOutConfirm, titleVisibility: .visible) {
                Button("ログアウト", role: .destructive) {
                    jellyfinClient.signOut()
                }
                Button("キャンセル", role: .cancel) {}
            }
            .confirmationDialog("キャッシュを削除しますか？", isPresented: $showingClearCacheConfirm, titleVisibility: .visible) {
                Button("キャッシュを削除", role: .destructive) {
                    CoverImageCache.shared.clearAll()
                    ImageProcessor.shared.clearCache()
                    EPUBParser.clearDocumentCache()
                    cacheClearedNotice = true
                }
                Button("キャンセル", role: .cancel) {}
            }
        }
    }
}
