import ShioriCore
import SwiftUI

extension BookshelfView {
    /// Nothing to search, filter or add to yet: the empty state has all the actions of an empty library.
    @ToolbarContentBuilder
    var bookshelfToolbar: some ToolbarContent {
        if !catalog.isEmpty {
            libraryToolbar
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    isSearchRevealed = true
                }
                isSearchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color("AccentColor"))
            }
            .accessibilityLabel("検索")
            .accessibilityIdentifier("bookshelf.search")

            Menu {
                Section("絞り込み") {
                    Picker("絞り込み", selection: $selectedFilter) {
                        ForEach(ShelfFilter.allCases) { filter in
                            Label(filter.label, systemImage: filterIcon(filter)).tag(filter)
                        }
                    }
                }

                Section("表示形式") {
                    Picker("表示形式", selection: Binding(
                        get: { settingsStore.shelfLayout },
                        set: { newVal in
                            settingsStore.shelfLayout = newVal
                            libraryStore.saveSettings()
                        },
                    )) {
                        ForEach(ShelfLayout.allCases) { layout in
                            Label(layout.label, systemImage: layout.icon).tag(layout)
                        }
                    }
                }

                Menu {
                    Picker("グループ", selection: Binding(
                        get: { selectedGrouping },
                        set: { newVal in
                            storedGrouping = newVal
                            let stacksSeries = ShelfGroupingRule.stacksSeries(
                                afterSelecting: newVal, current: settingsStore.stackSeriesOnShelf,
                            )
                            guard stacksSeries != settingsStore.stackSeriesOnShelf else { return }
                            settingsStore.stackSeriesOnShelf = stacksSeries
                            libraryStore.saveSettings()
                        },
                    )) {
                        ForEach(ShelfGrouping.allCases) { grouping in
                            Label(grouping.label, systemImage: grouping.icon).tag(grouping)
                        }
                    }
                } label: {
                    Label("グループ", systemImage: selectedGrouping.icon)
                }

                Menu {
                    Picker("テーマ", selection: Binding(
                        get: { settingsStore.shelfAppearance },
                        set: { newVal in
                            settingsStore.shelfAppearance = newVal
                            libraryStore.saveSettings()
                        },
                    )) {
                        ForEach(ShelfAppearance.allCases) { appearance in
                            Label(appearance.label, systemImage: appearance.icon).tag(appearance)
                        }
                    }
                } label: {
                    Label("テーマ", systemImage: activeAppearance.icon)
                }

                Menu {
                    Picker("並び替え", selection: $sortOrder) {
                        ForEach(ShelfSortOrder.allCases) { order in
                            Label(order.label, systemImage: sortIcon(order)).tag(order)
                        }
                    }
                } label: {
                    Label("並び替え", systemImage: "arrow.up.arrow.down")
                }
            } label: {
                Image(systemName: ShioriToolbarIcons.filter(active: selectedFilter != .all))
                    .foregroundStyle(Color("AccentColor"))
            }
            .tint(.primary)
            .accessibilityIdentifier("bookshelf.filter")

            Menu {
                importButton
                Button {
                    showingNewShelfAlert = true
                } label: {
                    Label("本棚を作成", systemImage: "folder.badge.plus")
                }
                if jellyfinClient.isAuthenticationExpired {
                    Button {
                        showingConnectionSheet = true
                    } label: {
                        Label("再ログイン", systemImage: "person.badge.key")
                    }
                } else if jellyfinClient.isConnected {
                    Button {
                        Task { await libraryStore.syncJellyfinLibraryReportingFailure(to: toastCenter) }
                    } label: {
                        Label("Jellyfin と同期", systemImage: "arrow.triangle.2.circlepath")
                    }
                } else {
                    Button {
                        showingConnectionSheet = true
                    } label: {
                        Label("Jellyfin に接続", systemImage: "server.rack")
                    }
                }
            } label: {
                if isImporting {
                    ProgressView()
                } else {
                    Image(systemName: ShioriToolbarIcons.add)
                        .foregroundStyle(Color("AccentColor"))
                }
            }
            .tint(.primary)
            .accessibilityLabel("追加")
            .accessibilityIdentifier("bookshelf.add")
        }
    }

    func filterIcon(_ filter: ShelfFilter) -> String {
        switch filter {
            case .all: "tray.full"
            case .unread: "circle.dotted"
            case .reading: "book.pages"
            case .completed: "checkmark.circle"
            case .favorites: "heart"
            case .downloaded: "arrow.down.circle"
        }
    }

    func sortIcon(_ order: ShelfSortOrder) -> String {
        switch order {
            case .recentlyRead, .dateAddedNewest, .titleDescending, .yearNewest:
                "arrow.down"
            case .titleAscending, .authorAscending, .yearOldest:
                "arrow.up"
        }
    }
}
