import ShioriCore
import SwiftUI

/// Discovery & browsing tab: Authors, Titles, Recommended, Recently Added, and Random shuffle shelves.
struct DiscoverView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager

    @State private var randomSeed: UInt64 = UInt64(Date().timeIntervalSince1970)
    @State private var detailBook: MangaItem?

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var isWoodShelf: Bool {
        libraryStore.settings.shelfLayout == .shelf
    }

    private var authorGroups: [MangaSeriesGroup] {
        let unknownAuthor = ShioriL10n.text("作者不明")
        return libraryStore.groupBooks(libraryStore.books, by: .author)
            .filter { $0.name != unknownAuthor }
    }

    private var allTitleGroups: [MangaSeriesGroup] {
        libraryStore.groupIntoSeries(libraryStore.books)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var recommended: [MangaSeriesGroup] {
        libraryStore.recommendedSeries(limit: 12)
    }

    private var recentlyAdded: [MangaSeriesGroup] {
        libraryStore.recentlyAddedSeries(limit: 12)
    }

    private var randomPicks: [MangaSeriesGroup] {
        libraryStore.randomSeries(seed: randomSeed, limit: 12)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                WoodShelfBackdrop(appearance: appearance)

                if libraryStore.books.isEmpty {
                    ContentUnavailableView("本がありません", systemImage: "sparkles")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            // 1. Quick Directory Browse Cards: Authors & Titles
                            browseShortcutsRow
                                .padding(.bottom, 4)

                            // 2. Recommended
                            if !recommended.isEmpty {
                                shelfCarouselSection(
                                    title: String(localized: "おすすめ"),
                                    groups: recommended
                                ) {
                                    NavigationLink {
                                        DiscoverSeriesGridView(
                                            title: String(localized: "おすすめ"),
                                            groups: libraryStore.recommendedSeries(limit: 60),
                                            onOpenBook: onOpenBook
                                        )
                                    } label: {
                                        seeAllLabel
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            // 3. Recently Added
                            if !recentlyAdded.isEmpty {
                                shelfCarouselSection(
                                    title: String(localized: "最近追加"),
                                    groups: recentlyAdded
                                ) {
                                    NavigationLink {
                                        DiscoverSeriesGridView(
                                            title: String(localized: "最近追加"),
                                            groups: libraryStore.recentlyAddedSeries(limit: 60),
                                            onOpenBook: onOpenBook
                                        )
                                    } label: {
                                        seeAllLabel
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            // 4. Random with Shuffle button
                            if !randomPicks.isEmpty {
                                shelfCarouselSection(
                                    title: String(localized: "ランダム"),
                                    groups: randomPicks
                                ) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            randomSeed = UInt64.random(in: 1...UInt64.max)
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "shuffle")
                                                .font(.caption2.weight(.semibold))
                                            Text("シャッフル")
                                                .font(.caption.weight(.medium))
                                        }
                                        .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    .refreshable {
                        await libraryStore.syncBooksFromJellyfin()
                    }
                }
            }
            .navigationTitle("見つける")
            .shioriScreenStyle(appearance)
            .sheet(item: $detailBook) { book in
                BookDetailSheet(book: book, onRead: onOpenBook)
            }
        }
    }

    // MARK: - Top Browse Shortcuts (Authors / Titles)

    private var browseShortcutsRow: some View {
        HStack(spacing: 12) {
            NavigationLink {
                AuthorsDirectoryView(onOpenBook: onOpenBook)
            } label: {
                browseCard(
                    title: String(localized: "著者"),
                    subtitle: String(localized: "\(authorGroups.count)名"),
                    systemImage: "person.2.fill"
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                TitlesDirectoryView(onOpenBook: onOpenBook)
            } label: {
                browseCard(
                    title: String(localized: "タイトル別"),
                    subtitle: String(localized: "\(allTitleGroups.count)作品"),
                    systemImage: "textformat.abc"
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
    }

    private func browseCard(title: String, subtitle: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Shelf Carousel Section

    private var seeAllLabel: some View {
        HStack(spacing: 3) {
            Text("すべて見る")
                .font(.caption.weight(.medium))
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.secondary)
    }

    private func shelfCarouselSection<Trailing: View>(
        title: String,
        groups: [MangaSeriesGroup],
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer()
                trailing()
            }
            .padding(.horizontal, 16)

            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 14) {
                        ForEach(groups) { group in
                            seriesOrBookTile(group: group)
                                .frame(width: 104)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }
                .scrollTargetBehavior(.viewAligned)

                if isWoodShelf {
                    WoodShelfPlankView(isDarkWood: palette.isDarkWood)
                }
            }
        }
    }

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
                        primaryDownloadState: downloadManager.state(for: rep),
                        showCloudBadge: false
                    )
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
                    .frame(height: 18, alignment: .top)
                }
            }
            .buttonStyle(.plain)
        } else if let book = group.books.first {
            VStack(alignment: .leading, spacing: 6) {
                BookCoverView(
                    book: book,
                    bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                    downloadState: downloadManager.state(for: book),
                    showCloudBadge: false
                )
                .onTapGesture { handleTap(book) }
                .contextMenu {
                    Button { detailBook = book } label: {
                        Label("詳細", systemImage: "info.circle")
                    }
                    Button { libraryStore.toggleFavorite(bookId: book.id) } label: {
                        Label(
                            book.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"),
                            systemImage: book.isFavorite ? "heart.slash" : "heart"
                        )
                    }
                    if book.source == .jellyfin && !downloadManager.isDownloaded(book) {
                        Button { libraryStore.downloadBook(book) } label: {
                            Label("ダウンロード", systemImage: "arrow.down.circle")
                        }
                    }
                }
                Text(book.displaySeriesName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .frame(height: 18, alignment: .top)
            }
        }
    }

    private func handleTap(_ book: MangaItem) {
        if downloadManager.isDownloaded(book) {
            onOpenBook(book, nil)
        } else if book.source == .jellyfin {
            libraryStore.downloadBook(book)
        } else {
            detailBook = book
        }
    }
}

// MARK: - Authors Directory

struct AuthorsDirectoryView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    enum AuthorSortOrder: String, CaseIterable, Identifiable {
        case bookCountDescending = "冊数が多い順"
        case nameAscending = "名前順"
        case recentlyRead = "最近読んだ順"
        case random = "ランダム"

        var id: String { rawValue }
        var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
        var icon: String {
            switch self {
            case .bookCountDescending: return "number"
            case .nameAscending: return "textformat"
            case .recentlyRead: return "clock"
            case .random: return "shuffle"
            }
        }
    }

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @State private var searchText = ""
    @State private var sortOrder: AuthorSortOrder = .bookCountDescending
    @State private var randomSeed: UInt64 = UInt64(Date().timeIntervalSince1970)

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var filteredAuthors: [MangaSeriesGroup] {
        let unknownAuthor = ShioriL10n.text("作者不明")
        var list = libraryStore.groupBooks(libraryStore.books, by: .author)
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(q) }
        }

        let unknown = list.filter { $0.name == unknownAuthor }
        var known = list.filter { $0.name != unknownAuthor }

        switch sortOrder {
        case .bookCountDescending:
            known.sort { lhs, rhs in
                if lhs.books.count != rhs.books.count { return lhs.books.count > rhs.books.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .nameAscending:
            known.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .recentlyRead:
            known.sort { lhs, rhs in
                let lDate = lhs.books.compactMap(\.lastReadDate).max() ?? .distantPast
                let rDate = rhs.books.compactMap(\.lastReadDate).max() ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                if lhs.books.count != rhs.books.count { return lhs.books.count > rhs.books.count }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .random:
            known = Self.seededShuffle(known, seed: randomSeed)
        }

        return known + unknown
    }

    private static func seededShuffle(_ items: [MangaSeriesGroup], seed: UInt64) -> [MangaSeriesGroup] {
        var copy = items
        guard copy.count > 1 else { return copy }
        var state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        func nextRandom() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            if i != j { copy.swapAt(i, j) }
        }
        return copy
    }

    private func representativeCoverBook(for group: MangaSeriesGroup) -> MangaItem? {
        group.books.first(where: { $0.primaryImageTag != nil }) ?? group.books.first
    }

    private func seriesPreviewText(for group: MangaSeriesGroup) -> String {
        var seen = Set<String>()
        var names: [String] = []
        for book in group.books {
            let s = book.displaySeriesName
            if !s.isEmpty && seen.insert(s).inserted {
                names.append(s)
                if names.count >= 3 { break }
            }
        }
        return names.joined(separator: "・")
    }

    var body: some View {
        ZStack {
            WoodShelfBackdrop(appearance: appearance)

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(filteredAuthors) { authorGroup in
                        NavigationLink {
                            AuthorWorksView(authorName: authorGroup.name, onOpenBook: onOpenBook)
                        } label: {
                            HStack(spacing: 12) {
                                if let coverBook = representativeCoverBook(for: authorGroup) {
                                    BookCoverView(
                                        book: coverBook,
                                        bookmarkColor: nil,
                                        downloadState: downloadManager.state(for: coverBook),
                                        showCloudBadge: false
                                    )
                                    .frame(width: 40)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(authorGroup.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)

                                    let preview = seriesPreviewText(for: authorGroup)
                                    if !preview.isEmpty {
                                        Text(preview)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer(minLength: 6)

                                Text("\(authorGroup.books.count)冊")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.secondary)

                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .navigationTitle("著者")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "検索")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("並び替え", selection: $sortOrder) {
                        ForEach(AuthorSortOrder.allCases) { order in
                            Label(order.title, systemImage: order.icon).tag(order)
                        }
                    }
                    if sortOrder == .random {
                        Divider()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                randomSeed = UInt64.random(in: 1...UInt64.max)
                            }
                        } label: {
                            Label("シャッフル", systemImage: "shuffle")
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .foregroundStyle(Color("AccentColor"))
                }
                .tint(.primary)
            }
        }
        .onChange(of: sortOrder) { _, newValue in
            if newValue == .random {
                randomSeed = UInt64.random(in: 1...UInt64.max)
            }
        }
        .shioriScreenStyle(appearance)
    }
}

// MARK: - Titles Directory

struct TitlesDirectoryView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    @State private var detailBook: MangaItem?

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var filteredGroups: [MangaSeriesGroup] {
        let all = libraryStore.groupIntoSeries(libraryStore.books)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var columnCount: Int {
        sizeClass == .regular ? 5 : 3
    }

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(filteredGroups) { group in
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
                            }
                        }
                        .buttonStyle(.plain)
                    } else if let book = group.books.first {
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
                                } else {
                                    detailBook = book
                                }
                            }
                            Text(book.displayTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("タイトル別")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "検索")
        .shioriScreenStyle(appearance)
        .sheet(item: $detailBook) { book in
            BookDetailSheet(book: book, onRead: onOpenBook)
        }
    }
}

// MARK: - See All Grid for Recommended / Recently Added

struct DiscoverSeriesGridView: View {
    let title: String
    let groups: [MangaSeriesGroup]
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailBook: MangaItem?

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var columnCount: Int {
        sizeClass == .regular ? 5 : 3
    }

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(groups) { group in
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
                            }
                        }
                        .buttonStyle(.plain)
                    } else if let book = group.books.first {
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
                                } else {
                                    detailBook = book
                                }
                            }
                            Text(book.displayTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
        .sheet(item: $detailBook) { book in
            BookDetailSheet(book: book, onRead: onOpenBook)
        }
    }
}
