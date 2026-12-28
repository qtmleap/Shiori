import ShioriCore
import SwiftUI

struct AuthorsDirectoryView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    enum AuthorSortOrder: String, CaseIterable, Identifiable {
        case bookCountDescending = "冊数が多い順"
        case nameAscending = "名前順"
        case recentlyRead = "最近読んだ順"
        case random = "ランダム"

        var id: String {
            rawValue
        }

        var title: LocalizedStringKey {
            LocalizedStringKey(rawValue)
        }

        var icon: String {
            switch self {
                case .bookCountDescending: "number"
                case .nameAscending: "textformat"
                case .recentlyRead: "clock"
                case .random: "shuffle"
            }
        }
    }

    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchText = ""
    /// `searchText` after a pause in typing; the only one that filters.
    @State private var query = ""
    @State private var resultCache = DirectoryQueryCache<ResultKey, [MangaSeriesGroup]>()
    @State private var isSearchRevealed = false
    @FocusState private var isSearchFocused: Bool
    @State private var sortOrder: AuthorSortOrder = .bookCountDescending
    @State private var randomSeed: UInt64 = .init(Date().timeIntervalSince1970)
    @State private var availableWidth: CGFloat = 0

    private struct ResultKey: Equatable {
        let generation: Int
        let query: String
        let sortOrder: AuthorSortOrder
        let randomSeed: UInt64
    }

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
        let key = ResultKey(
            generation: catalog.snapshot.generation, query: query, sortOrder: sortOrder, randomSeed: randomSeed,
        )
        return resultCache.value(for: key, compute: computeAuthors)
    }

    private func computeAuthors() -> [MangaSeriesGroup] {
        let unknownAuthor = ShioriL10n.text("作者不明")
        var list = catalog.allAuthorGroups
        if query.isEmpty && sortOrder == .bookCountDescending {
            return list
        }
        if !query.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(query) }
        }

        let unknown = list.filter { $0.name == unknownAuthor }
        var known = list.filter { $0.name != unknownAuthor }

        switch sortOrder {
            case .bookCountDescending:
                known.sort { lhs, rhs in
                    if lhs.books.count != rhs.books.count {
                        return lhs.books.count > rhs.books.count
                    }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            case .nameAscending:
                known.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            case .recentlyRead:
                known.sort { lhs, rhs in
                    let lDate = lhs.books.compactMap(\.lastReadDate).max() ?? .distantPast
                    let rDate = rhs.books.compactMap(\.lastReadDate).max() ?? .distantPast
                    if lDate != rDate {
                        return lDate > rDate
                    }
                    if lhs.books.count != rhs.books.count {
                        return lhs.books.count > rhs.books.count
                    }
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
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58476D1CE4E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D049BB133111EB
            return mixed ^ (mixed >> 31)
        }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            if i != j {
                copy.swapAt(i, j)
            }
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
            let series = book.displaySeriesName
            if !series.isEmpty && seen.insert(series).inserted {
                names.append(series)
                if names.count >= 3 {
                    break
                }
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
                    .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.75),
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
                            },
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
                searchText: searchText,
            )
        }
        .debouncedSearch(searchText, into: $query)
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
                                randomSeed = UInt64.random(in: 1 ... UInt64.max)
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
                randomSeed = UInt64.random(in: 1 ... UInt64.max)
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
