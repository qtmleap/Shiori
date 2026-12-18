import ShioriCore
import SwiftUI

struct BookshelfView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var jellyfinClient: JellyfinClient
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedShelfId: String? = nil
    @State private var selectedFilter: ShelfFilter = .all
    @State private var selectedGrouping: ShelfGrouping = .series
    @State private var sortOrder: ShelfSortOrder = .recentlyRead
    @State private var searchText: String = ""
    @State private var isSearchRevealed = false
    @FocusState private var isSearchFocused: Bool
    @State private var showingConnectionSheet = false
    @State private var showingNewShelfAlert = false
    @State private var newShelfName = ""
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    private var activeAppearance: ShelfAppearance {
        if let sid = selectedShelfId,
           let shelf = libraryStore.shelves.first(where: { $0.id == sid }),
           let override = shelf.appearanceOverride {
            return override
        }
        return libraryStore.settings.shelfAppearance
    }

    private var activeLayout: ShelfLayout {
        libraryStore.settings.shelfLayout
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: activeAppearance)
    }

    private var filteredBooks: [MangaItem] {
        libraryStore.filteredBooks(
            shelfId: selectedShelfId,
            filter: selectedFilter,
            searchText: searchText,
            sortOrder: sortOrder
        )
    }

    private var shelfColumns: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: isRegularWidth)
    }

    var body: some View {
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
                        if selectedShelfId == nil && selectedFilter == .all && searchText.isEmpty && !libraryStore.continueReadingBooks.isEmpty {
                            continueReadingSection
                        }

                        // 3. Bookshelf Content
                        if filteredBooks.isEmpty {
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
                                get: { libraryStore.settings.shelfLayout },
                                set: { newVal in
                                    libraryStore.settings.shelfLayout = newVal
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
                                    libraryStore.settings.stackSeriesOnShelf = (newVal == .series)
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
                                get: { libraryStore.settings.shelfAppearance },
                                set: { newVal in
                                    libraryStore.settings.shelfAppearance = newVal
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
                ForEach(libraryStore.shelves) { shelf in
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

    private var continueReadingSection: some View {
        let items = Array(libraryStore.continueReadingBooks.prefix(8))
        return VStack(alignment: .leading, spacing: 8) {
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
        Button {
            handleBookTap(book)
        } label: {
            HStack(spacing: 14) {
                BookCoverView(
                    book: book,
                    bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                    downloadState: downloadManager.state(for: book)
                )
                .frame(width: isRegularWidth ? 60 : 52)

                VStack(alignment: .leading, spacing: 6) {
                    Text(book.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(palette.primaryText)
                    HStack {
                        Text("P.\(book.currentPage + 1) / \(max(book.totalPages, 1))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(book.progress * 100))%")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    ProgressView(value: book.progress)
                        .tint(Color.accentColor)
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

    // MARK: - Apple Books-style Horizontal Swipe Shelves (Author / Genre / Year)

    private var categorizedSwipeShelvesView: some View {
        let groups = libraryStore.groupBooks(filteredBooks, by: selectedGrouping)
        return LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    NavigationLink {
                        if selectedGrouping == .author {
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
                                if selectedGrouping == .author {
                                    let seriesGroups = libraryStore.groupIntoSeries(group.books)
                                    ForEach(seriesGroups.prefix(20)) { seriesGroup in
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
        return LazyVStack(spacing: 4) {
            if libraryStore.settings.stackSeriesOnShelf {
                let groups = libraryStore.groupIntoSeries(filteredBooks)
                let rows = groups.chunked(into: shelfColumns)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, rowGroups in
                    VStack(spacing: 0) {
                        HStack(alignment: .bottom, spacing: 14) {
                            ForEach(rowGroups) { group in
                                seriesOrBookTile(group: group)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(0..<max(0, shelfColumns - rowGroups.count), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                        WoodShelfPlankView(isDarkWood: isDarkWood)
                    }
                }
            } else {
                let rows = filteredBooks.chunked(into: shelfColumns)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, rowBooks in
                    VStack(spacing: 0) {
                        HStack(alignment: .bottom, spacing: 14) {
                            ForEach(rowBooks) { book in
                                singleBookTile(book: book)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(0..<max(0, shelfColumns - rowBooks.count), id: \.self) { _ in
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
            if libraryStore.settings.stackSeriesOnShelf {
                ForEach(libraryStore.groupIntoSeries(filteredBooks)) { group in
                    seriesOrBookTile(group: group)
                }
            } else {
                ForEach(filteredBooks) { book in
                    singleBookTile(book: book)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var compactListView: some View {
        LazyVStack(spacing: 10) {
            ForEach(filteredBooks) { book in
                HStack(spacing: 12) {
                    BookCoverView(
                        book: book,
                        bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                        downloadState: downloadManager.state(for: book)
                    )
                    .frame(width: 52)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(book.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(2)
                            if book.isFavorite {
                                Image(systemName: "heart.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        if let author = book.author, !author.isEmpty {
                            Text(author)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            if book.totalPages > 0 {
                                Text("P.\(book.currentPage + 1) / \(book.totalPages)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if downloadManager.isDownloaded(book) {
                                Label("DL済", systemImage: "checkmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    Button {
                        detailBook = book
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture { handleBookTap(book) }
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Tiles (Fixed-height metadata footer so EVERY cover bottom & title baseline aligns pixel-perfect!)

    @ViewBuilder
    private func seriesOrBookTile(group: MangaSeriesGroup) -> some View {
        if group.books.count > 1, let rep = group.representativeBook {
            NavigationLink {
                SeriesDetailView(seriesName: group.name, onOpenBook: onOpenBook)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    StackedSeriesCardView(
                        group: group,
                        primaryBookmarkColor: libraryStore.bookmarks(for: rep.id).first?.ribbonColor,
                        primaryDownloadState: downloadManager.state(for: rep)
                    )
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
                        if group.overallProgress > 0 {
                            ProgressView(value: group.overallProgress)
                                .tint(Color.accentColor)
                                .scaleEffect(y: 0.7)
                        } else {
                            Color.clear.frame(height: 4)
                        }
                    }
                    .frame(height: 28, alignment: .top)
                }
            }
            .buttonStyle(.plain)
        } else if let onlyBook = group.books.first {
            singleBookTile(book: onlyBook)
        }
    }

    private func singleBookTile(book: MangaItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(
                book: book,
                bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                downloadState: downloadManager.state(for: book)
            )
            .onTapGesture { handleBookTap(book) }
            .contextMenu {
                Button { detailBook = book } label: {
                    Label("詳細", systemImage: "info.circle")
                }
                Button { libraryStore.toggleFavorite(bookId: book.id) } label: {
                    Label(book.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"), systemImage: book.isFavorite ? "heart.slash" : "heart")
                }
                if book.source == .jellyfin && !downloadManager.isDownloaded(book) {
                    Button { libraryStore.downloadBook(book) } label: {
                        Label("ダウンロード", systemImage: "arrow.down.circle")
                    }
                }
                Button(role: .destructive) { libraryStore.deleteBook(book) } label: {
                    Label("削除", systemImage: "trash")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Text(book.displayTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    if book.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                if book.progress > 0 && !book.isCompleted {
                    ProgressView(value: book.progress)
                        .tint(Color.accentColor)
                        .scaleEffect(y: 0.7)
                } else if book.isCompleted {
                    Text("読了")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Color.clear.frame(height: 4)
                }
            }
            .frame(height: 28, alignment: .top)
        }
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
            } else if libraryStore.books.isEmpty {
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
        if downloadManager.isDownloaded(book) {
            onOpenBook(book, nil)
        } else if book.source == .jellyfin {
            libraryStore.downloadBook(book)
        } else {
            detailBook = book
        }
    }
}

private struct CategoryBooksGridView: View {
    let title: String
    let books: [MangaItem]
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var availableWidth: CGFloat = 0

    private var appearance: ShelfAppearance { libraryStore.settings.shelfAppearance }
    private var palette: ShioriPalette { ShioriPalette(appearance: appearance) }
    private var columnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: sizeClass == .regular)
    }

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(books) { book in
                    VStack(alignment: .leading, spacing: 6) {
                        BookCoverView(
                            book: book,
                            bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                            downloadState: downloadManager.state(for: book)
                        )
                        .onTapGesture {
                            if downloadManager.isDownloaded(book) {
                                onOpenBook(book, nil)
                            } else if book.source == .jellyfin {
                                libraryStore.downloadBook(book)
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(book.displayTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            if book.progress > 0 && !book.isCompleted {
                                ProgressView(value: book.progress)
                                    .tint(Color.accentColor)
                                    .scaleEffect(y: 0.7)
                            } else {
                                Color.clear.frame(height: 4)
                            }
                        }
                        .frame(height: 28, alignment: .top)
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

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
