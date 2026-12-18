import ShioriCore
import SwiftUI

/// Discovery & browsing tab: Authors, Titles, Recommended, Recently Added, and Random shuffle shelves.
struct DiscoverView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var randomSeed: UInt64 = UInt64(Date().timeIntervalSince1970)
    @State private var detailBook: MangaItem?

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var isWoodShelf: Bool {
        settingsStore.shelfLayout == .shelf
    }

    var body: some View {
        // Stale-while-revalidate snapshot reads: O(1) prefixes of pre-computed lists, evaluated once per body.
        let recommended = catalog.recommendedSeries(limit: 12)
        let recentlyAdded = catalog.recentlyAddedSeries(limit: 12)
        let randomPicks = catalog.randomSeries(seed: randomSeed, limit: 12)
        NavigationStack {
            ZStack {
                WoodShelfBackdrop(appearance: appearance)

                if catalog.isEmpty {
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
                                    // P0-3: value-based link; the 60-item list is resolved lazily by the destination.
                                    NavigationLink(value: DiscoverSeeAllRoute.recommended) {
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
                                    NavigationLink(value: DiscoverSeeAllRoute.recentlyAdded) {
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
            .navigationDestination(for: DiscoverSeeAllRoute.self) { route in
                DiscoverSeriesGridView(route: route, onOpenBook: onOpenBook)
            }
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
                    subtitle: String(localized: "\(catalog.discoverAuthorGroups.count)名"),
                    systemImage: "person.2.fill"
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                TitlesDirectoryView(onOpenBook: onOpenBook)
            } label: {
                browseCard(
                    title: String(localized: "タイトル別"),
                    subtitle: String(localized: "\(catalog.discoverTitleGroups.count)作品"),
                    systemImage: "textformat.abc"
                )
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.secondaryText.opacity(0.75))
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
        .foregroundStyle(palette.secondaryText)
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
                                .frame(width: ShioriLayout.carouselCoverWidth(isRegular: isRegularWidth))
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
        if group.books.count > 1 {
            NavigationLink {
                SeriesDetailView(seriesName: group.name, onOpenBook: onOpenBook)
            } label: {
                SeriesStackCaptionTile(group: group, palette: palette, showCloudBadge: false, captionHeight: 18)
            }
            .buttonStyle(.plain)
        } else if let book = group.books.first {
            CaptionedBookTile(
                book: book,
                caption: book.displaySeriesName,
                palette: palette,
                showCloudBadge: false,
                captionHeight: 18,
                showsContextMenu: true,
                zoomSourcePrefix: "discover",
                onTap: { handleTap(book) },
                onShowDetail: { detailBook = libraryStore.live(book) }
            )
        }
    }

    private func handleTap(_ book: MangaItem) {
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

/// Destinations of the Discover "すべて見る" links (resolved lazily by `DiscoverSeriesGridView`).
enum DiscoverSeeAllRoute: Hashable {
    case recommended
    case recentlyAdded

    var title: String {
        switch self {
        case .recommended: return String(localized: "おすすめ")
        case .recentlyAdded: return String(localized: "最近追加")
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

    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    @State private var isSearchRevealed = false
    @FocusState private var isSearchFocused: Bool
    @State private var sortOrder: AuthorSortOrder = .bookCountDescending
    @State private var randomSeed: UInt64 = UInt64(Date().timeIntervalSince1970)
    @State private var availableWidth: CGFloat = 0

    private var authorColumnCount: Int {
        availableWidth >= 1000 ? 3 : 2
    }

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var filteredAuthors: [MangaSeriesGroup] {
        let unknownAuthor = ShioriL10n.text("作者不明")
        var list = catalog.allAuthorGroups
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty && sortOrder == .bookCountDescending {
            return list
        }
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

    private func isMagazineIssue(_ book: MangaItem) -> Bool {
        book.title.contains("[雑誌]") || book.title.contains("月号")
    }

    private func representativeCoverBook(for group: MangaSeriesGroup) -> MangaItem? {
        // Prefer a real non-magazine cover image so anthology contributors show their own works
        group.books.first(where: { $0.primaryImageTag != nil && !isMagazineIssue($0) })
            ?? group.books.first(where: { $0.primaryImageTag != nil })
    }

    private func seriesPreviewText(for group: MangaSeriesGroup) -> String {
        let nonMagazine = group.books.filter { !isMagazineIssue($0) }
        let source = nonMagazine.isEmpty ? group.books : nonMagazine
        var seen = Set<String>()
        var names: [String] = []
        for book in source {
            let s = book.displaySeriesName
            if !s.isEmpty && seen.insert(s).inserted {
                names.append(s)
                if names.count >= 3 { break }
            }
        }
        return names.joined(separator: "・")
    }

    @ViewBuilder
    private func authorLeadingThumbnail(for group: MangaSeriesGroup) -> some View {
        if let coverBook = representativeCoverBook(for: group) {
            // No ribbon (as before); the download badge observes only this book's progress inside the leaf.
            BookStateReader(book: coverBook) { _, download in
                BookCoverView(book: coverBook, downloadProgress: download, showCloudBadge: false)
            }
            .frame(width: 40)
        } else {
            let initial = group.name.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? "?"
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                Text(initial)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color.accentColor)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.75)
            )
            .frame(width: 40, height: 57)
        }
    }

    var body: some View {
        ZStack {
            WoodShelfBackdrop(appearance: appearance)

            ScrollView {
                VStack(spacing: 10) {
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
                        .padding(.bottom, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    let authors = filteredAuthors
                    if sizeClass == .regular {
                        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: authorColumnCount)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(authors) { authorGroup in
                                authorRowCard(authorGroup)
                            }
                        }
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(authors) { authorGroup in
                                authorRowCard(authorGroup)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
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
        .navigationTitle("著者")
        .navigationBarTitleDisplayMode(.inline)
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
                    Image(systemName: ShioriToolbarIcons.sort)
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

    private func authorRowCard(_ authorGroup: MangaSeriesGroup) -> some View {
        NavigationLink {
            AuthorWorksView(authorName: authorGroup.name, onOpenBook: onOpenBook)
        } label: {
            HStack(spacing: 12) {
                authorLeadingThumbnail(for: authorGroup)

                VStack(alignment: .leading, spacing: 3) {
                    Text(authorGroup.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    let preview = seriesPreviewText(for: authorGroup)
                    if !preview.isEmpty {
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                Text("\(authorGroup.books.count)冊")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryText.opacity(0.75))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Titles Directory

struct TitlesDirectoryView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    @State private var isSearchRevealed = false
    @FocusState private var isSearchFocused: Bool
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var filteredGroups: [MangaSeriesGroup] {
        let all = catalog.discoverTitleGroups
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var columnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: sizeClass == .regular)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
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
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
                LazyVGrid(columns: columns, spacing: 18) {
                ForEach(filteredGroups) { group in
                    if group.books.count > 1 {
                        NavigationLink {
                            SeriesDetailView(seriesName: group.name, onOpenBook: onOpenBook)
                        } label: {
                            SeriesStackCaptionTile(group: group, palette: palette)
                        }
                        .buttonStyle(.plain)
                    } else if let book = group.books.first {
                        CaptionedBookTile(
                            book: book,
                            caption: book.displayTitle,
                            palette: palette,
                            zoomSourcePrefix: "titles",
                            onTap: { handleTap(book) }
                        )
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
        .shioriPullToRevealSearch(
            isRevealed: $isSearchRevealed,
            isFocused: isSearchFocused,
            searchText: searchText
        )
        .navigationTitle("タイトル別")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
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
            }
        }
        .shioriScreenStyle(appearance)
        .sheet(item: $detailBook) { book in
            BookDetailSheet(book: book, onRead: onOpenBook)
        }
    }

    private func handleTap(_ book: MangaItem) {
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

// MARK: - See All Grid for Recommended / Recently Added

struct DiscoverSeriesGridView: View {
    let route: DiscoverSeeAllRoute
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var columnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: sizeClass == .regular)
    }

    /// Resolved only when this destination is shown (O(1) prefix of the pre-computed top-60 list).
    private var groups: [MangaSeriesGroup] {
        switch route {
        case .recommended: return catalog.recommendedSeries(limit: 60)
        case .recentlyAdded: return catalog.recentlyAddedSeries(limit: 60)
        }
    }

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(groups) { group in
                    if group.books.count > 1 {
                        NavigationLink {
                            SeriesDetailView(seriesName: group.name, onOpenBook: onOpenBook)
                        } label: {
                            SeriesStackCaptionTile(group: group, palette: palette)
                        }
                        .buttonStyle(.plain)
                    } else if let book = group.books.first {
                        CaptionedBookTile(
                            book: book,
                            caption: book.displayTitle,
                            palette: palette,
                            zoomSourcePrefix: "discovergrid",
                            onTap: { handleTap(book) }
                        )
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
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
        .sheet(item: $detailBook) { book in
            BookDetailSheet(book: book, onRead: onOpenBook)
        }
    }

    private func handleTap(_ book: MangaItem) {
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
