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
    @State private var showingSignOutConfirm = false
    @State private var showingClearCacheConfirm = false
    @State private var toastMessage: String?
    @State private var toastIsError = false
    @State private var toastDismissTask: Task<Void, Never>?

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var formattedDownloadedSize: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: downloadManager.totalDownloadedBytes())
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
                                if let msg = libraryStore.lastSyncMessage {
                                    showToast(msg, isError: libraryStore.lastSyncFailed)
                                }
                            }
                        } label: {
                            HStack {
                                settingsLabel("今すぐ同期", systemImage: "arrow.triangle.2.circlepath")
                                Spacer()
                                if libraryStore.isSyncingJellyfin {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(libraryStore.isSyncingJellyfin)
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
                    Text("本棚")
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
            .onChange(of: libraryStore.settings) { _, _ in
                libraryStore.saveState()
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
            .confirmationDialog("キャッシュを削除しますか？", isPresented: $showingClearCacheConfirm, titleVisibility: .visible) {
                Button("キャッシュを削除", role: .destructive) {
                    CoverImageCache.shared.clearAll()
                    ImageProcessor.shared.clearCache()
                    EPUBParser.clearDocumentCache()
                    showToast(String(localized: "キャッシュを削除しました"))
                }
                Button("キャンセル", role: .cancel) {}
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
