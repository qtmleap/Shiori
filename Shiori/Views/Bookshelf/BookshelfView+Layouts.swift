import ShioriCore
import SwiftUI

extension BookshelfView {
    // MARK: - Apple Books-style Horizontal Swipe Shelves (Author / Genre / Year)

    var categorizedSwipeShelvesView: some View {
        let shelves = queryCache.categorized {
            let groups = libraryStore.groupBooks(filteredBooks(), by: selectedGrouping, sortOrder: sortOrder)
            let isAuthor = selectedGrouping == .author
            return groups.map { group in
                CategorizedShelf(
                    group: group,
                    seriesPreview: isAuthor ? Array(libraryStore.groupIntoSeries(group.books).prefix(20)) : nil,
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
                                onOpenBook: onOpenBook,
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
                                .foregroundStyle(palette.secondaryText)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.tertiaryText)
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
                                            .frame(width: ShioriLayout.carouselCoverWidth(
                                                isRegular: isRegularWidth,
                                                compactWidth: 102,
                                            ))
                                    }
                                } else {
                                    ForEach(group.books.prefix(20)) { book in
                                        singleBookTile(book: book)
                                            .frame(width: ShioriLayout.carouselCoverWidth(
                                                isRegular: isRegularWidth,
                                                compactWidth: 102,
                                            ))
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

    var woodBookshelfView: some View {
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
                            ForEach(0 ..< max(0, columns - row.items.count), id: \.self) { _ in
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
                            ForEach(0 ..< max(0, columns - row.items.count), id: \.self) { _ in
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

    var modernGridView: some View {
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

    var compactListView: some View {
        LazyVStack(spacing: 10) {
            ForEach(filteredBooks()) { book in
                ShelfListRow(
                    book: book,
                    palette: palette,
                    onTap: { handleBookTap(book) },
                    onShowDetail: { detailBook = libraryStore.live(book) },
                )
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Tiles (Fixed-height metadata footer so EVERY cover bottom & title baseline aligns pixel-perfect!)

    func seriesOrBookTile(group: MangaSeriesGroup) -> some View {
        ShelfSeriesTile(
            group: group,
            palette: palette,
            onOpenBook: onOpenBook,
            onTapBook: { handleBookTap($0) },
            onShowDetail: { detailBook = libraryStore.live($0) },
        )
    }

    func singleBookTile(book: MangaItem) -> some View {
        ShelfBookTile(
            book: book,
            palette: palette,
            onTap: { handleBookTap(book) },
            onShowDetail: { detailBook = libraryStore.live(book) },
        )
    }
}
