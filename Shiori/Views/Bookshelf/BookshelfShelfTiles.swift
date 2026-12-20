import ShioriCore
import SwiftUI

struct ShelfBookTile: View {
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
                    downloadProgress: download,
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
                        onShowDetail: onShowDetail,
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

struct ShelfSeriesTile: View {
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
                            primaryDownloadProgress: download,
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
                onShowDetail: { onShowDetail(onlyBook) },
            )
        }
    }
}

// MARK: - Category Grid

struct CategoryBooksGridView: View {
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

struct CategoryBookTile: View {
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
                    downloadProgress: download,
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
