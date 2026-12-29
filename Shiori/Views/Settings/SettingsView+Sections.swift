import ShioriCore
import SwiftUI

extension SettingsView {
    /// Shown only while changes are waiting for a write that failed.
    @ViewBuilder
    var persistenceSection: some View {
        if libraryStore.persistenceWriteError != nil {
            Section {
                Label("変更を保存できていません", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(palette.warningText)
                    .shioriCardRow(appearance)

                Button {
                    retryPendingWrites()
                } label: {
                    HStack {
                        settingsLabel("保存を再試行", systemImage: "arrow.clockwise")
                        Spacer()
                        if isRetryingSave {
                            ProgressView()
                        }
                    }
                }
                .disabled(isRetryingSave)
                .shioriCardRow(appearance)
            }
        }
    }

    var jellyfinSection: some View {
        Section {
            switch JellyfinConnectionStatus(
                hasSession: jellyfinClient.session != nil,
                isAuthenticationExpired: jellyfinClient.isAuthenticationExpired,
            ) {
                case .connected:
                    connectedRows
                case .expired:
                    jellyfinStatusRow {
                        Label("認証の有効期限が切れました", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.warningText)
                    }
                    connectionSheetButton("再ログイン", systemImage: "person.badge.key")
                case .disconnected:
                    jellyfinStatusRow {
                        Text("未接続")
                            .foregroundStyle(palette.secondaryText)
                    }
                    connectionSheetButton("サーバーに接続", systemImage: "link")
                        .accessibilityIdentifier("settings.jellyfin.connect")
            }
        } header: {
            sectionHeader("Jellyfin")
        }
    }

    @ViewBuilder
    private var connectedRows: some View {
        jellyfinStatusRow {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("接続済み")
                    .foregroundStyle(palette.secondaryText)
            }
        }

        Button {
            Task {
                let outcome = await libraryStore.syncJellyfinLibraryReportingFailure(to: toastCenter)
                if case .completed = outcome, let message = catalog.lastSyncMessage {
                    toastCenter.show(message)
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
    }

    private func jellyfinStatusRow(@ViewBuilder value: () -> some View) -> some View {
        LabeledContent {
            value()
        } label: {
            Label {
                Text("ステータス")
            } icon: {
                JellyfinLogoView(size: 21)
                    .frame(width: 24, height: 24)
            }
        }
        .shioriCardRow(appearance)
    }

    /// Signing in again leaves the local library as it is.
    private func connectionSheetButton(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Button {
            showingConnectionSheet = true
        } label: {
            settingsLabel(title, systemImage: systemImage)
        }
        .shioriCardRow(appearance)
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .foregroundStyle(palette.secondaryText)
    }

    private func retryPendingWrites() {
        isRetryingSave = true
        Task {
            let saved = await libraryStore.retryPendingPersistenceWrites()
            isRetryingSave = false
            if saved {
                toastCenter.show(String(localized: "保存しました"))
            } else {
                let reason = libraryStore.persistenceWriteError ?? ""
                toastCenter.show(PersistenceFeedback.writeFailure(reason), isError: true)
            }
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
                Text("アプリアイコン")
            }
            .shioriCardRow(appearance)
        } header: {
            sectionHeader("本棚")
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
            sectionHeader("リーダー")
        }

        Section {
            TextReadingStyleControls(style: $settingsStore.settings.textStyle, appearance: appearance)
        } header: {
            sectionHeader("テキストEPUB")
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
            sectionHeader("プライバシー")
        }
    }
}
