import ShioriCore
import SwiftUI

struct BookshelfView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) var libraryStore
    @Environment(CatalogStore.self) var catalog
    @Environment(ReadingStateStore.self) var readingStore
    @Environment(SettingsStore.self) var settingsStore
    @Environment(DownloadManager.self) var downloadManager
    @Environment(JellyfinClient.self) var jellyfinClient
    @Environment(AppToastCenter.self) var toastCenter: AppToastCenter?
    @Environment(\.horizontalSizeClass) var sizeClass

    @State var selectedShelfId: String?
    @State var selectedFilter: ShelfFilter = .all
    @AppStorage("shiori.shelfGrouping") var storedGrouping: ShelfGrouping = .series
    @State var sortOrder: ShelfSortOrder = .recentlyRead
    @State var searchText: String = ""
    /// `searchText` after a 150 ms debounce; drives filtering so typing never re-filters per keystroke.
    @State var debouncedSearchText: String = ""
    @State var isSearchRevealed = false
    @FocusState var isSearchFocused: Bool
    @State var showingConnectionSheet = false
    @State var showingNewShelfAlert = false
    @State var newShelfName = ""
    @State var detailBook: MangaItem?
    @State var shelfPendingDeletion: CustomShelf?
    @State var showingFileImporter = false
    @State var isImporting = false
    @State var availableWidth: CGFloat = 0
    /// Memoized filter / sort / grouping / row-chunking results (plain reference, resolved synchronously in body).
    @State var queryCache = BookshelfQueryCache()

    var isRegularWidth: Bool {
        sizeClass == .regular
    }

    var activeAppearance: ShelfAppearance {
        if let sid = selectedShelfId,
           let shelf = catalog.shelves.first(where: { $0.id == sid }),
           let override = shelf.appearanceOverride
        {
            return override
        }
        return settingsStore.shelfAppearance
    }

    var activeLayout: ShelfLayout {
        settingsStore.shelfLayout
    }

    var selectedGrouping: ShelfGrouping {
        ShelfGroupingRule.effective(stored: storedGrouping, stacksSeries: settingsStore.stackSeriesOnShelf)
    }

    var palette: ShioriPalette {
        ShioriPalette(appearance: activeAppearance)
    }

    var trimmedQuery: String {
        debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isUnfilteredDefaultOrder: Bool {
        selectedShelfId == nil && selectedFilter == .all && trimmedQuery.isEmpty && sortOrder == .recentlyRead
    }

    var shelfColumns: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: isRegularWidth)
    }

    /// Every observable input of the shelf query. Reading these subscribes `body` to exactly the changes that can
    /// alter the result; anything else hits the memo cache.
    var currentQueryKey: BookshelfQueryCache.Key {
        BookshelfQueryCache.Key(
            catalogRevision: catalog.revision,
            snapshotGeneration: catalog.snapshot.generation,
            // `refreshLocalFileIndex()` bumps this on every foreground, so only depend on it when it matters.
            localFilesRevision: selectedFilter == .downloaded ? downloadManager.localFilesRevision : 0,
            shelfId: selectedShelfId,
            filter: selectedFilter,
            searchText: trimmedQuery,
            sortOrder: sortOrder,
            grouping: selectedGrouping,
            stackSeries: settingsStore.stackSeriesOnShelf,
        )
    }

    func filteredBooks() -> [MangaItem] {
        queryCache.books {
            libraryStore.filteredBooks(
                shelfId: selectedShelfId,
                filter: selectedFilter,
                searchText: trimmedQuery,
                sortOrder: sortOrder,
            )
        }
    }

    func seriesGroups() -> [MangaSeriesGroup] {
        queryCache.seriesGroups {
            if isUnfilteredDefaultOrder {
                let snapshotGroups = catalog.allSeriesGroups
                // Stale-while-revalidate: right after the first sync the snapshot may still be empty.
                if !snapshotGroups.isEmpty || catalog.isEmpty {
                    return snapshotGroups
                }
            }
            return libraryStore.groupIntoSeries(filteredBooks(), sortOrder: sortOrder)
        }
    }

    var isShelfEmpty: Bool {
        // P1-4: the unfiltered default order never needs a sorted copy just to test emptiness.
        isUnfilteredDefaultOrder ? catalog.isEmpty : filteredBooks().isEmpty
    }

    var body: some View {
        let _ = queryCache.prepare(currentQueryKey)
        let showsContinueReading = selectedShelfId == nil && selectedFilter == .all && searchText.isEmpty
        let continueBooks = showsContinueReading ? readingStore.continueReadingBooks : []
        NavigationStack {
            ZStack {
                WoodShelfBackdrop(appearance: activeAppearance)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !catalog.isEmpty, isSearchRevealed || !searchText.isEmpty {
                            ShioriPullToSearchBar(
                                prompt: "検索",
                                palette: palette,
                                text: $searchText,
                                isFocused: $isSearchFocused,
                                onCancel: {
                                    searchText = ""
                                    debouncedSearchText = ""
                                    isSearchFocused = false
                                    withAnimation(.snappy(duration: 0.22)) {
                                        isSearchRevealed = false
                                    }
                                },
                            )
                            .padding(.horizontal, 16)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        // 1. Single-row Custom Shelves bar (status filters live in the top-right filter menu)
                        if !catalog.isEmpty {
                            customShelvesBar
                        }

                        // Active status filter indicator badge (only shown when non-all filter is active)
                        if selectedFilter != .all, !catalog.isEmpty {
                            HStack(spacing: 8) {
                                Button {
                                    selectedFilter = .all
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "line.3.horizontal.decrease")
                                        Text(selectedFilter.label)
                                        Image(systemName: "xmark")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                        }

                        // 2. Continue Reading (full-width for 1 book, ~85% horizontal carousel for 2+)
                        if !continueBooks.isEmpty {
                            continueReadingSection(Array(continueBooks.prefix(8)))
                        }

                        // 3. Bookshelf Content
                        if isShelfEmpty {
                            emptyShelfView
                        } else if selectedGrouping == .author || selectedGrouping == .genre || selectedGrouping == .year {
                            categorizedSwipeShelvesView
                        } else if activeLayout == .list {
                            compactListView
                        } else if activeLayout == .shelf {
                            woodBookshelfView
                        } else {
                            modernGridView
                        }
                    }
                    .padding(.vertical, 10)
                }
                .refreshable {
                    await libraryStore.syncJellyfinLibraryReportingFailure(to: toastCenter)
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    if abs(newWidth - availableWidth) > 1 {
                        availableWidth = newWidth
                    }
                }
                .shioriPullToRevealSearch(
                    isRevealed: $isSearchRevealed,
                    isFocused: isSearchFocused,
                    searchText: searchText,
                )
            }
            .task(id: searchText) {
                let text = searchText
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // Clearing applies immediately.
                    if debouncedSearchText != text {
                        debouncedSearchText = text
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                debouncedSearchText = text
            }
            // Search and filters have no controls on an empty library, so they must not outlast it.
            .onChange(of: catalog.isEmpty) { _, _ in
                isSearchRevealed = false
                searchText = ""
                selectedFilter = .all
                selectedShelfId = nil
            }
            .navigationTitle("本棚")
            .toolbar { bookshelfToolbar }
            .alert("本棚を作成", isPresented: $showingNewShelfAlert) {
                TextField("本棚名", text: $newShelfName)
                Button("作成") {
                    libraryStore.addShelf(name: newShelfName)
                    newShelfName = ""
                }
                Button("キャンセル", role: .cancel) {
                    newShelfName = ""
                }
            }
            .confirmationDialog(
                "本棚を削除しますか？",
                isPresented: Binding(
                    get: { shelfPendingDeletion != nil },
                    set: {
                        if !$0 {
                            shelfPendingDeletion = nil
                        }
                    },
                ),
                titleVisibility: .visible,
                presenting: shelfPendingDeletion,
            ) { shelf in
                Button("「\(shelf.displayName)」を削除", role: .destructive) { deleteShelf(shelf) }
                Button("キャンセル", role: .cancel) {}
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: LocalBookImportTypes.allowedContentTypes,
                allowsMultipleSelection: true,
                onCompletion: handleImport,
            )
            .sheet(item: $detailBook) { book in
                BookDetailSheet(book: book)
            }
            .sheet(isPresented: $showingConnectionSheet) {
                ServerConnectionView(onComplete: { showingConnectionSheet = false })
            }
        }
        .shioriScreenStyle(activeAppearance)
    }
}
