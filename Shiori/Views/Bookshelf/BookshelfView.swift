import ShioriCore
import SwiftUI

struct BookshelfView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(JellyfinClient.self) private var jellyfinClient
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedShelfId: String? = nil
    @State private var selectedFilter: ShelfFilter = .all
    @State private var selectedGrouping: ShelfGrouping = .series
    @State private var sortOrder: ShelfSortOrder = .recentlyRead
    @State private var searchText: String = ""
    /// `searchText` after a 150 ms debounce; drives filtering so typing never re-filters per keystroke.
    @State private var debouncedSearchText: String = ""
    @State private var isSearchRevealed = false
    @FocusState private var isSearchFocused: Bool
    @State private var showingConnectionSheet = false
    @State private var showingNewShelfAlert = false
    @State private var newShelfName = ""
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0
    /// Memoized filter / sort / grouping / row-chunking results (plain reference, resolved synchronously in body).
    @State private var queryCache = BookshelfQueryCache()

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    private var activeAppearance: ShelfAppearance {
        if let sid = selectedShelfId,
           let shelf = catalog.shelves.first(where: { $0.id == sid }),
           let override = shelf.appearanceOverride {
            return override
        }
        return settingsStore.shelfAppearance
    }

    private var activeLayout: ShelfLayout {
        settingsStore.shelfLayout
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: activeAppearance)
    }

    private var trimmedQuery: String {
        debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isUnfilteredDefaultOrder: Bool {
        selectedShelfId == nil && selectedFilter == .all && trimmedQuery.isEmpty && sortOrder == .recentlyRead
    }

    private var shelfColumns: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: isRegularWidth)
    }

    /// Every observable input of the shelf query. Reading these subscribes `body` to exactly the changes that can
    /// alter the result; anything else hits the memo cache.
    private var currentQueryKey: BookshelfQueryCache.Key {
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
            stackSeries: settingsStore.stackSeriesOnShelf
        )
    }

    private func filteredBooks() -> [MangaItem] {
        queryCache.books {
            libraryStore.filteredBooks(
                shelfId: selectedShelfId,
                filter: selectedFilter,
                searchText: trimmedQuery,
                sortOrder: sortOrder
            )
        }
    }

    private func seriesGroups() -> [MangaSeriesGroup] {
        queryCache.seriesGroups {
            if isUnfilteredDefaultOrder {
                let snapshotGroups = catalog.allSeriesGroups
                // Stale-while-revalidate: right after the first sync the snapshot may still be empty.
                if !snapshotGroups.isEmpty || catalog.isEmpty { return snapshotGroups }
            }
            return libraryStore.groupIntoSeries(filteredBooks())
        }
    }

    private var isShelfEmpty: Bool {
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
                        if isSearchRevealed || !searchText.isEmpty {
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
                                }
                            )
                            .padding(.horizontal, 16)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        // 1. Single-row Custom Shelves bar (status filters live in the top-right filter menu)
                        customShelvesBar

                        // Active status filter indicator badge (only shown when non-all filter is active)
                        if selectedFilter != .all {
                            HStack(spacing: 8) {
                                Button {
                                    selectedFilter = .all
                                } label: {
                                    Label("\(selectedFilter.label) ✕", systemImage: "line.3.horizontal.decrease")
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
                    await libraryStore.syncBooksFromJellyfin()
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
                    searchText: searchText
                )
            }
            .task(id: searchText) {
                let text = searchText
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // Clearing applies immediately.
                    if debouncedSearchText != text { debouncedSearchText = text }
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                debouncedSearchText = text
            }
            .navigationTitle("本棚")
            .toolbar {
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
                                }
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
                                    selectedGrouping = newVal
                                    settingsStore.stackSeriesOnShelf = (newVal == .series)
                                    libraryStore.saveSettings()
                                }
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
                                }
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
                        Image(systemName: selectedFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(Color("AccentColor"))
                    }
                    .tint(.primary)

                    Menu {
                        Button {
                            showingNewShelfAlert = true
                        } label: {
                            Label("本棚を作成", systemImage: "folder.badge.plus")
                        }
                        if jellyfinClient.isConnected {
                            Button {
                                Task { await libraryStore.syncBooksFromJellyfin() }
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
                        Image(systemName: "plus.circle")
                            .foregroundStyle(Color("AccentColor"))
                    }
                    .tint(.primary)
                }
            }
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
            .sheet(item: $detailBook) { book in
                BookDetailSheet(book: book, onRead: onOpenBook)
            }
            .sheet(isPresented: $showingConnectionSheet) {
                ServerConnectionView()
            }
        }
        .shioriScreenStyle(activeAppearance)
    }

    private func filterIcon(_ filter: ShelfFilter) -> String {
        switch filter {
        case .all: return "tray.full"
        case .unread: return "circle.dotted"
        case .reading: return "book.pages"
        case .completed: return "checkmark.circle"
        case .favorites: return "heart"
        case .downloaded: return "arrow.down.circle"
        }
    }

    private func sortIcon(_ order: ShelfSortOrder) -> String {
        switch order {
        case .recentlyRead, .dateAddedNewest, .titleDescending, .yearNewest:
            return "arrow.down"
        case .titleAscending, .authorAscending, .yearOldest:
            return "arrow.up"
        }
    }

    // MARK: - Custom Shelves Bar

    private var customShelvesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shelfPill(title: String(localized: "全巻"), icon: "books.vertical.fill", isSelected: selectedShelfId == nil) {
                    selectedShelfId = nil
                }
                ForEach(catalog.shelves) { shelf in
                    shelfPill(title: shelf.displayName, icon: shelf.iconName, isSelected: selectedShelfId == shelf.id) {
                        selectedShelfId = shelf.id
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            if selectedShelfId == shelf.id { selectedShelfId = nil }
                            libraryStore.deleteShelf(id: shelf.id)
                        } label: {
                            Label("本棚を削除", systemImage: "trash")
                        }
                    }
                }
                Button {
                    showingNewShelfAlert = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .frame(width: 32, height: 32)
                        .background(palette.surface.opacity(0.85), in: Circle())
                        .foregroundStyle(palette.primaryText)
                }
                .accessibilityLabel("本棚を作成")
            }
            .padding(.horizontal, 16)
        }
    }

    private func shelfPill(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(
                    isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(palette.surface.opacity(0.88)),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : palette.primaryText)
        }
    }

    // MARK: - Continue Reading (Full-width for 1 book, ~85% width horizontal carousel for 2+)

    private func continueReadingSection(_ items: [MangaItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("続きから読む")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 16)

            if isRegularWidth {
                if items.count == 1, let onlyBook = items.first {
                    HStack {
                        continueReadingCard(book: onlyBook)
                            .frame(maxWidth: 420)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(items) { book in
                                continueReadingCard(book: book)
                                    .frame(width: 340)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 16)
                    }
                    .scrollTargetBehavior(.viewAligned)
                }
            } else if items.count == 1, let onlyBook = items.first {
                continueReadingCard(book: onlyBook)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(items) { book in
                            continueReadingCard(book: book)
                                .containerRelativeFrame(.horizontal, count: 10, span: 8, spacing: 12)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                }
                .scrollTargetBehavior(.viewAligned)
            }
        }
    }

    private func continueReadingCard(book: MangaItem) -> some View {
        ContinueReadingCard(
            book: book,
            isRegularWidth: isRegularWidth,
            palette: palette,
            onTap: { handleBookTap(book) }
        )
    }

    // MARK: - Apple Books-style Horizontal Swipe Shelves (Author / Genre / Year)

    private var categorizedSwipeShelvesView: some View {
        let shelves = queryCache.categorized {
            let groups = libraryStore.groupBooks(filteredBooks(), by: selectedGrouping)
            let isAuthor = selectedGrouping == .author
            return groups.map { group in
                CategorizedShelf(
                    group: group,
                    seriesPreview: isAuthor ? Array(libraryStore.groupIntoSeries(group.books).prefix(20)) : nil
                )
            }
        }
        let isAuthorGrouping = selectedGrouping == .author
        return LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(shelves) { shelf in
                let group = shelf.group
                VStack(alignment: .leading, spacing: 8) {
                    NavigationLink {
                        if isAuthorGrouping {
                            AuthorWorksView(authorName: group.name, onOpenBook: onOpenBook)
                        } else {
                            CategoryBooksGridView(
                                title: group.name,
                                books: group.books,
                                onOpenBook: onOpenBook
                            )
                        }
                    } label: {
                        HStack {
                            Text(group.name)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            Spacer()
                            Text("\(group.books.count)冊")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                    }
                    .buttonStyle(.plain)

                    VStack(spacing: 0) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .bottom, spacing: 14) {
                                if let seriesPreview = shelf.seriesPreview {
                                    ForEach(seriesPreview) { seriesGroup in
                                        seriesOrBookTile(group: seriesGroup)
                                            .frame(width: ShioriLayout.carouselCoverWidth(isRegular: isRegularWidth, compactWidth: 102))
                                    }
                                } else {
                                    ForEach(group.books.prefix(20)) { book in
                                        singleBookTile(book: book)
                                            .frame(width: ShioriLayout.carouselCoverWidth(isRegular: isRegularWidth, compactWidth: 102))
                                    }
                                }
                            }
                            .scrollTargetLayout()
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                        }
                        .scrollTargetBehavior(.viewAligned)

                        if activeLayout == .shelf {
                            WoodShelfPlankView(isDarkWood: palette.isDarkWood)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Wood Bookshelf View

    private var woodBookshelfView: some View {
        let isDarkWood = palette.isDarkWood
        let columns = shelfColumns
        return LazyVStack(spacing: 4) {
            if settingsStore.stackSeriesOnShelf {
                let rows = queryCache.seriesRows(columns: columns) { seriesGroups() }
                ForEach(rows) { row in
                    VStack(spacing: 0) {
                        HStack(alignment: .bottom, spacing: 14) {
                            ForEach(row.items) { group in
                                seriesOrBookTile(group: group)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(0..<max(0, columns - row.items.count), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                        WoodShelfPlankView(isDarkWood: isDarkWood)
                    }
                }
            } else {
                let rows = queryCache.bookRows(columns: columns) { filteredBooks() }
                ForEach(rows) { row in
                    VStack(spacing: 0) {
                        HStack(alignment: .bottom, spacing: 14) {
                            ForEach(row.items) { book in
                                singleBookTile(book: book)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(0..<max(0, columns - row.items.count), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                        WoodShelfPlankView(isDarkWood: isDarkWood)
                    }
                }
            }
        }
    }

    // MARK: - Modern Grid & Compact List

    private var modernGridView: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: shelfColumns)
        return LazyVGrid(columns: columns, spacing: 18) {
            if settingsStore.stackSeriesOnShelf {
                ForEach(seriesGroups()) { group in
                    seriesOrBookTile(group: group)
                }
            } else {
                ForEach(filteredBooks()) { book in
                    singleBookTile(book: book)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var compactListView: some View {
        LazyVStack(spacing: 10) {
            ForEach(filteredBooks()) { book in
                ShelfListRow(
                    book: book,
                    palette: palette,
                    onTap: { handleBookTap(book) },
                    onShowDetail: { detailBook = libraryStore.live(book) }
                )
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Tiles (Fixed-height metadata footer so EVERY cover bottom & title baseline aligns pixel-perfect!)

    private func seriesOrBookTile(group: MangaSeriesGroup) -> some View {
        ShelfSeriesTile(
            group: group,
            palette: palette,
            onOpenBook: onOpenBook,
            onTapBook: { handleBookTap($0) },
            onShowDetail: { detailBook = libraryStore.live($0) }
        )
    }

    private func singleBookTile(book: MangaItem) -> some View {
        ShelfBookTile(
            book: book,
            palette: palette,
            onTap: { handleBookTap(book) },
            onShowDetail: { detailBook = libraryStore.live(book) }
        )
    }

    private var emptyShelfView: some View {
        VStack(spacing: 16) {
            Image(systemName: "books.vertical")
                .font(.system(size: 40))
                .foregroundStyle(palette.primaryText.opacity(0.45))
            Text("書籍なし")
                .font(.headline)
                .foregroundStyle(palette.primaryText)

            if !jellyfinClient.isConnected {
                Button {
                    showingConnectionSheet = true
                } label: {
                    Label("Jellyfin に接続", systemImage: "server.rack")
                }
                .buttonStyle(.borderedProminent)
            } else if catalog.isEmpty {
                Button {
                    Task { await libraryStore.syncBooksFromJellyfin() }
                } label: {
                    Label("Jellyfin と同期", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }

    private func handleBookTap(_ book: MangaItem) {
        let live = libraryStore.live(book)
        if downloadManager.isDownloaded(live) {
            onOpenBook(live, nil)
        } else if live.source == .jellyfin {
            libraryStore.downloadBook(live)
        } else {
            detailBook = live
        }
    }
}

// MARK: - Query Memoization

/// One categorized (author / genre / year) swipe shelf, with the author's series stacks pre-grouped.
private struct CategorizedShelf: Identifiable {
    let group: MangaSeriesGroup
    let seriesPreview: [MangaSeriesGroup]?

    var id: String { group.id }
}

/// A shelf row with a stable identity (the first element's ID), so rows are not rebuilt on every change.
private struct ShelfRow<Item: Identifiable>: Identifiable where Item.ID == String {
    let id: String
    let items: [Item]
}

/// Memoizes the bookshelf's filter → sort → grouping → row chunking pipeline.
///
/// A plain (non-observable) reference held in `@State` and resolved synchronously from `body`: when the key is
/// unchanged every accessor is O(1), so re-evaluations triggered by unrelated state (search bar reveal, sheets,
/// continue-reading reorders) never re-sort or re-group the library.
@MainActor
private final class BookshelfQueryCache {
    struct Key: Hashable {
        var catalogRevision: Int
        var snapshotGeneration: Int
        var localFilesRevision: Int
        var shelfId: String?
        var filter: ShelfFilter
        var searchText: String
        var sortOrder: ShelfSortOrder
        var grouping: ShelfGrouping
        var stackSeries: Bool
    }

    private var key: Key?
    private var cachedBooks: [MangaItem]?
    private var cachedSeriesGroups: [MangaSeriesGroup]?
    private var cachedCategorized: [CategorizedShelf]?
    private var cachedSeriesRows: (columns: Int, rows: [ShelfRow<MangaSeriesGroup>])?
    private var cachedBookRows: (columns: Int, rows: [ShelfRow<MangaItem>])?

    /// Invalidates every memoized result when `key` differs from the last one.
    func prepare(_ newKey: Key) {
        guard newKey != key else { return }
        key = newKey
        cachedBooks = nil
        cachedSeriesGroups = nil
        cachedCategorized = nil
        cachedSeriesRows = nil
        cachedBookRows = nil
    }

    func books(_ compute: () -> [MangaItem]) -> [MangaItem] {
        if let cachedBooks { return cachedBooks }
        let result = compute()
        cachedBooks = result
        return result
    }

    func seriesGroups(_ compute: () -> [MangaSeriesGroup]) -> [MangaSeriesGroup] {
        if let cachedSeriesGroups { return cachedSeriesGroups }
        let result = compute()
        cachedSeriesGroups = result
        return result
    }

    func categorized(_ compute: () -> [CategorizedShelf]) -> [CategorizedShelf] {
        if let cachedCategorized { return cachedCategorized }
        let result = compute()
        cachedCategorized = result
        return result
    }

    func seriesRows(columns: Int, _ groups: () -> [MangaSeriesGroup]) -> [ShelfRow<MangaSeriesGroup>] {
        if let cachedSeriesRows, cachedSeriesRows.columns == columns { return cachedSeriesRows.rows }
        let rows = Self.rows(from: groups(), columns: columns)
        cachedSeriesRows = (columns, rows)
        return rows
    }

    func bookRows(columns: Int, _ books: () -> [MangaItem]) -> [ShelfRow<MangaItem>] {
        if let cachedBookRows, cachedBookRows.columns == columns { return cachedBookRows.rows }
        let rows = Self.rows(from: books(), columns: columns)
        cachedBookRows = (columns, rows)
        return rows
    }

    private static func rows<Item: Identifiable>(from items: [Item], columns: Int) -> [ShelfRow<Item>] where Item.ID == String {
        items.chunked(into: columns).compactMap { chunk in
            guard let first = chunk.first else { return nil }
            return ShelfRow(id: "row-\(first.id)", items: chunk)
        }
    }
}

// MARK: - Bookshelf Tiles (per-book observation lives here, never in `BookshelfView.body`)

private struct ContinueReadingCard: View {
    let book: MangaItem
    let isRegularWidth: Bool
    let palette: ShioriPalette
    let onTap: () -> Void

    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "continue-\(book.id)"
        BookStateReader(book: book) { reading, download in
            Button {
                readerTransition?.markSource(sourceID)
                onTap()
            } label: {
                HStack(spacing: 14) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download
                    )
                    .frame(width: isRegularWidth ? 60 : 52)
                    .shioriReaderZoomSource(id: sourceID)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(palette.primaryText)
                        ContinueReadingProgress(state: reading)
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}

/// Page label, percentage and progress bar of a continue-reading card (live `BookReadingState`).
private struct ContinueReadingProgress: View {
    let state: BookReadingState

    var body: some View {
        HStack {
            Text("P.\(state.currentPage + 1) / \(max(state.totalPages, 1))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(Int(state.progress * 100))%")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(Color.accentColor)
        }
        ProgressView(value: state.progress)
            .tint(Color.accentColor)
    }
}

private struct ShelfListRow: View {
    let book: MangaItem
    let palette: ShioriPalette
    let onTap: () -> Void
    let onShowDetail: () -> Void

    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "list-\(book.id)"
        BookStateReader(book: book) { reading, download in
            HStack(spacing: 12) {
                BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download
                )
                .frame(width: 52)
                .shioriReaderZoomSource(id: sourceID)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(book.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2)
                        BookFavoriteHeart(state: reading, font: .caption2)
                    }
                    if let author = book.author, !author.isEmpty {
                        Text(author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ShelfListRowStatus(reading: reading, download: download)
                }
                Spacer()
                Button {
                    onShowDetail()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture {
                readerTransition?.markSource(sourceID)
                onTap()
            }
        }
    }
}

private struct ShelfListRowStatus: View {
    let reading: BookReadingState
    let download: BookDownloadProgress

    var body: some View {
        HStack(spacing: 8) {
            if reading.totalPages > 0 {
                Text("P.\(reading.currentPage + 1) / \(reading.totalPages)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if download.state.isDownloaded {
                Label("DL済", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ShelfBookTile: View {
    let book: MangaItem
    let palette: ShioriPalette
    let onTap: () -> Void
    let onShowDetail: () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "shelf-\(book.id)"
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download
                )
                .shioriReaderZoomSource(id: sourceID)
                .onTapGesture {
                    readerTransition?.markSource(sourceID)
                    onTap()
                }
                .contextMenu {
                    BookContextMenuItems(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                        libraryStore: libraryStore,
                        allowsDelete: true,
                        onShowDetail: onShowDetail
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 3) {
                        Text(book.displayTitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        BookFavoriteHeart(state: reading, font: .system(size: 9))
                    }
                    BookTileProgressBar(state: reading, showsCompletedLabel: true)
                }
                .frame(height: 28, alignment: .top)
            }
        }
    }
}

private struct ShelfSeriesTile: View {
    let group: MangaSeriesGroup
    let palette: ShioriPalette
    let onOpenBook: (MangaItem, Int?) -> Void
    let onTapBook: (MangaItem) -> Void
    let onShowDetail: (MangaItem) -> Void

    var body: some View {
        if group.books.count > 1, let rep = group.representativeBook {
            NavigationLink {
                SeriesDetailView(seriesName: group.name, onOpenBook: onOpenBook)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    BookStateReader(book: rep) { reading, download in
                        StackedSeriesCardView(
                            group: group,
                            primaryReadingState: reading,
                            primaryDownloadProgress: download
                        )
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(group.name)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text("\(group.books.count)冊")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        SeriesOverallProgressBar(books: group.books)
                    }
                    .frame(height: 28, alignment: .top)
                }
            }
            .buttonStyle(.plain)
        } else if let onlyBook = group.books.first {
            ShelfBookTile(
                book: onlyBook,
                palette: palette,
                onTap: { onTapBook(onlyBook) },
                onShowDetail: { onShowDetail(onlyBook) }
            )
        }
    }
}

// MARK: - Category Grid

private struct CategoryBooksGridView: View {
    let title: String
    let books: [MangaItem]
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var availableWidth: CGFloat = 0

    private var appearance: ShelfAppearance { settingsStore.shelfAppearance }
    private var palette: ShioriPalette { ShioriPalette(appearance: appearance) }
    private var columnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: sizeClass == .regular)
    }

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(books) { book in
                    CategoryBookTile(book: book, palette: palette) {
                        let live = libraryStore.live(book)
                        if downloadManager.isDownloaded(live) {
                            onOpenBook(live, nil)
                        } else if live.source == .jellyfin {
                            libraryStore.downloadBook(live)
                        }
                    }
                }
            }
            .padding(16)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(newWidth - availableWidth) > 1 {
                availableWidth = newWidth
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
    }
}

private struct CategoryBookTile: View {
    let book: MangaItem
    let palette: ShioriPalette
    let onTap: () -> Void

    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "category-\(book.id)"
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download
                )
                .shioriReaderZoomSource(id: sourceID)
                .onTapGesture {
                    readerTransition?.markSource(sourceID)
                    onTap()
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(book.displayTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    BookTileProgressBar(state: reading)
                }
                .frame(height: 28, alignment: .top)
            }
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
