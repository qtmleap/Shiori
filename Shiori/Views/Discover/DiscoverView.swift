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
