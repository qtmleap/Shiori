import ShioriCore
import SwiftUI

/// Shows all series and standalone books by a given author in a 3-column shelf grid.
struct AuthorWorksView: View {
    let authorName: String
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

    private var gridColumnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: sizeClass == .regular)
    }

    var body: some View {
        // P0-2: O(k) author index lookup + grouping of just this author's books, once per body.
        let seriesGroups = libraryStore.groupIntoSeries(catalog.authorBooks(named: authorName))
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(seriesGroups) { group in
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
                            showsContextMenu: true,
                            onTap: { handleTap(book) },
                            onShowDetail: { detailBook = libraryStore.live(book) },
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(newWidth - availableWidth) > 1 {
                availableWidth = newWidth
            }
        }
        .navigationTitle(authorName)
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
