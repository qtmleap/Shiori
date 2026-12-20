import ShioriCore
import SwiftUI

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
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(query) }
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
                        },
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
                                onTap: { handleTap(book) },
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
            searchText: searchText,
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
