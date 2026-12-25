import ShioriCore
import SwiftUI

struct DiscoverSeriesGridView: View {
    let route: DiscoverSeeAllRoute
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(CatalogStore.self) private var catalog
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

    /// Resolved only when this destination is shown (O(1) prefix of the pre-computed top-60 list).
    private var groups: [MangaSeriesGroup] {
        switch route {
            case .recommended: catalog.recommendedSeries(limit: 60)
            case .recentlyAdded: catalog.recentlyAddedSeries(limit: 60)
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
                            onTap: { onOpenBook(book, nil) },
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
    }
}
