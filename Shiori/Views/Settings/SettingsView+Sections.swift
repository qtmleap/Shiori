import ShioriCore
import SwiftUI

extension SettingsView {
    var jellyfinSection: some View {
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
                            toastCenter.show(msg, isError: catalog.lastSyncFailed)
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
    }

    @ViewBuilder
    var appearanceSection: some View {
        @Bindable var settingsStore = settingsStore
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

            AppIconSettingsRow(controller: appIconController, appearance: appearance) {
                settingsLabel("アプリアイコン", systemImage: "app.dashed")
            }
            .shioriCardRow(appearance)
        } header: {
            Text("本棚")
        }
    }

    @ViewBuilder
    var readerSection: some View {
        @Bindable var settingsStore = settingsStore
        Section {
            Picker("操作モード", selection: Binding(
                get: { settingsStore.settings.interactionMode },
                set: { newMode in
                    settingsStore.settings.interactionMode = newMode
                    settingsStore.settings.transitionStyle = newMode.recommendedTransition
                },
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

        Section {
            TextReadingStyleControls(style: $settingsStore.settings.textStyle, appearance: appearance)
        } header: {
            Text("テキストEPUB")
        } footer: {
            Text("小説などのテキスト主体のEPUBに適用されます。")
        }
    }

    var privacySection: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { lockManager.isLockEnabled },
                    set: { newValue in
                        Task {
                            let succeeded = await lockManager.setLockEnabled(newValue)
                            if !succeeded, let error = lockManager.lastAuthError {
                                toastCenter.show(error, isError: true)
                            }
                        }
                    },
                ),
            ) {
                settingsLabel(
                    "\(lockManager.biometricTypeName) でロック解除",
                    systemImage: lockManager.biometricIconName,
                )
            }
            .disabled(lockManager.isAuthenticating)
            .shioriCardRow(appearance)
        } header: {
            Text("プライバシー")
        } footer: {
            Text("バックグラウンド移行時にアプリをロックし、再開時に\(lockManager.biometricTypeName)で認証します。")
        }
    }
}
