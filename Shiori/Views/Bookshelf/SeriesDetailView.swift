import ShioriCore
import SwiftUI

struct SeriesDetailView: View {
    let seriesName: String
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    private var appearance: ShelfAppearance {
        settingsStore.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var gridColumnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: isRegularWidth)
    }

    var body: some View {
        // P0-2: O(k) index lookup (live items, volume order) — evaluated exactly once per body.
        let booksInSeries = catalog.seriesBooks(named: seriesName)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Full-width header card aligned cleanly with the volume grid at 16pt
                if !booksInSeries.isEmpty {
                    SeriesHeaderCard(
                        seriesName: seriesName,
                        books: booksInSeries,
                        isRegularWidth: isRegularWidth,
                        palette: palette,
                        onOpenBook: onOpenBook,
                        onTapBook: handleTap,
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(isRegularWidth ? 18 : 14)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                }

                // Volume grid aligned with header at 16pt
                let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(Array(booksInSeries.enumerated()), id: \.element.id) { index, book in
                        SeriesVolumeTile(
                            book: book,
                            seriesName: seriesName,
                            volumeIndex: index,
                            totalVolumes: booksInSeries.count,
                            palette: palette,
                            onTap: { handleTap(book) },
                            onShowDetail: { detailBook = libraryStore.live(book) },
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 14)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(newWidth - availableWidth) > 1 {
                availableWidth = newWidth
            }
        }
        .navigationTitle(seriesName)
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
        .toolbar {
            // `hasLocalFile` tracks only `localFilesRevision` (not per-book progress ticks).
            let downloadable = booksInSeries.filter { $0.source == .jellyfin && !downloadManager.hasLocalFile($0) }
            if !downloadable.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            for book in downloadable { libraryStore.downloadBook(book) }
                        } label: {
                            Label("全\(downloadable.count)巻をダウンロード", systemImage: "arrow.down.circle")
                        }
                    } label: {
                        Image(systemName: ShioriToolbarIcons.more)
                            .foregroundStyle(Color.accentColor)
                    }
                    .tint(.primary)
                }
            }
        }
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
