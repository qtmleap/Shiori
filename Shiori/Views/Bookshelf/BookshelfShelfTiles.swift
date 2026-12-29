import ShioriCore
import SwiftUI

private enum ShelfTileMetrics {
    /// Keeps the caption off the shelf plank below, as on the captioned tiles.
    static let bottomPadding: CGFloat = 5
}

/// VoiceOver wording shared by every book tile.
@MainActor
enum BookTileAccessibility {
    static func label(
        title: String, reading: BookReadingState, download: BookDownloadProgress, isSupported: Bool = true,
    ) -> String {
        var parts = [title]
        if reading.isCompleted {
            parts.append(String(localized: "読了"))
        } else if reading.isUnread {
            parts.append(String(localized: "未読"))
        } else {
            let percent = ReadingProgressMath.displayPercent(progress: reading.progress, isCompleted: false)
            parts.append("\(percent)%")
        }
        if reading.isFavorite {
            parts.append(String(localized: "お気に入り"))
        }
        if download.state.isDownloaded {
            parts.append(String(localized: "ダウンロード済み"))
        } else if !isSupported {
            parts.append(String(localized: "非対応の形式"))
        }
        return parts.joined(separator: "、")
    }

    static var openHint: String {
        String(localized: "ダブルタップで開きます")
    }
}

extension View {
    /// One VoiceOver element for a whole book tile. `open` is the button's action: the replacement element would
    /// otherwise have none of its own.
    func bookTileAccessibility(
        title: String, reading: BookReadingState, download: BookDownloadProgress, isSupported: Bool = true,
        open: @escaping () -> Void,
    ) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
            .accessibilityLabel(BookTileAccessibility.label(
                title: title, reading: reading, download: download, isSupported: isSupported,
            ))
            .accessibilityHint(BookTileAccessibility.openHint)
    }
}

struct ShelfBookTile: View {
    let book: MangaItem
    let palette: ShioriPalette
    let onTap: () -> Void
    let onShowDetail: () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition
    @ScaledMetric(relativeTo: .caption2) private var statusHeight: CGFloat = 14

    var body: some View {
        let sourceID = "shelf-\(book.id)"
        let open = {
            readerTransition?.markSource(sourceID)
            onTap()
        }
        BookStateReader(book: book) { reading, download in
            Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                    )
                    .shioriReaderZoomSource(id: sourceID)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top, spacing: 3) {
                            Text(book.displayTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(2, reservesSpace: true)
                                .multilineTextAlignment(.leading)
                            BookFavoriteHeart(state: reading, font: .caption2)
                        }
                        BookTileProgressBar(state: reading, showsCompletedLabel: true)
                            .frame(minHeight: statusHeight, alignment: .top)
                    }
                }
                .padding(.bottom, ShelfTileMetrics.bottomPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .bookTileAccessibility(
                title: book.displayTitle, reading: reading, download: download,
                isSupported: book.isSupportedFormat, open: open,
            )
            .accessibilityIdentifier("bookshelf.book.\(book.id)")
            .bookContextMenu(
                book: book,
                readingState: reading,
                downloadProgress: download,
                libraryStore: libraryStore,
                allowsDelete: true,
                onShowDetail: onShowDetail,
            )
        }
    }
}

struct ShelfSeriesTile: View {
    let group: MangaSeriesGroup
    let palette: ShioriPalette
    let onOpenBook: (MangaItem, Int?) -> Void
    let onTapBook: (MangaItem) -> Void
    let onShowDetail: (MangaItem) -> Void

    @ScaledMetric(relativeTo: .caption2) private var statusHeight: CGFloat = 14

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
                        Text(group.name)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2, reservesSpace: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // Same height as a single book's status row, so covers stay level on the plank.
                        HStack(spacing: 6) {
                            Text("\(group.books.count)冊")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                                .fixedSize()
                            SeriesOverallProgressBar(books: group.books)
                        }
                        .frame(minHeight: statusHeight, alignment: .top)
                    }
                }
                .padding(.bottom, ShelfTileMetrics.bottomPadding)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(group.name)、全\(group.books.count)冊")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bookshelf.series.\(group.name)")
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

    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.horizontalSizeClass) private var sizeClass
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

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(books) { book in
                    CategoryBookTile(book: book, palette: palette) {
                        onOpenBook(book, nil)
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
    @ScaledMetric(relativeTo: .caption2) private var statusHeight: CGFloat = 12

    var body: some View {
        let sourceID = "category-\(book.id)"
        let open = {
            readerTransition?.markSource(sourceID)
            onTap()
        }
        BookStateReader(book: book) { reading, download in
            Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                    )
                    .shioriReaderZoomSource(id: sourceID)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.displayTitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                        BookTileProgressBar(state: reading)
                            .frame(minHeight: statusHeight, alignment: .top)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .bookTileAccessibility(
                title: book.displayTitle, reading: reading, download: download,
                isSupported: book.isSupportedFormat, open: open,
            )
        }
    }
}
