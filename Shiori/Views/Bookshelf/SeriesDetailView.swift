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
                        onTapBook: handleTap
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
                            onShowDetail: { detailBook = libraryStore.live(book) }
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
                            for b in downloadable { libraryStore.downloadBook(b) }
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

/// Series header: resume target, author links, counts, CTA and series favorite.
/// Reads the volumes' live `BookReadingState`s here, so page turns only refresh this card.
private struct SeriesHeaderCard: View {
    let seriesName: String
    let books: [MangaItem]
    let isRegularWidth: Bool
    let palette: ShioriPalette
    let onOpenBook: (MangaItem, Int?) -> Void
    let onTapBook: (MangaItem) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let states = books.map { readingStore.state(for: $0) }
        if let primaryIndex = resumeIndex(states: states) {
            let primary = books[primaryIndex]
            let primaryState = states[primaryIndex]
            let headerSourceID = "series-header-\(primary.id)"
            HStack(alignment: .top, spacing: isRegularWidth ? 18 : 14) {
                BookCoverView(
                    book: primary,
                    readingState: primaryState,
                    downloadProgress: downloadManager.progress(for: primary),
                    showCloudBadge: false
                )
                .frame(width: isRegularWidth ? 108 : 82)
                .shioriReaderZoomSource(id: headerSourceID)

                VStack(alignment: .leading, spacing: 8) {
                    if isRegularWidth {
                        Text(seriesName)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2)
                    }
                    let authors = catalog.derived(forBookId: primary.id)?.authors ?? primary.normalizedAuthors
                    if authors.count == 1, let author = authors.first {
                        NavigationLink {
                            AuthorWorksView(authorName: author, onOpenBook: onOpenBook)
                        } label: {
                            HStack(spacing: 4) {
                                Text(author)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                    } else if authors.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(authors, id: \.self) { author in
                                    NavigationLink {
                                        AuthorWorksView(authorName: author, onOpenBook: onOpenBook)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text(author)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(palette.primaryText)
                                                .lineLimit(1)
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    let completed = states.filter(\.isCompleted).count
                    Text("全 \(books.count) 巻 • 読了 \(completed) 巻")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)

                    Spacer(minLength: 4)

                    HStack(spacing: 10) {
                        Button {
                            readerTransition?.markSource(headerSourceID)
                            onTapBook(primary)
                        } label: {
                            Label(
                                (primaryState.currentPage > 0 || primaryState.lastReadDate != nil)
                                    ? String(localized: "続きから読む")
                                    : String(localized: "1巻から読む"),
                                systemImage: "book.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)

                        let isSeriesFavorited = states.contains(where: \.isFavorite)
                        Button {
                            toggleSeriesFavorite(states: states)
                        } label: {
                            Image(systemName: isSeriesFavorited ? "heart.fill" : "heart")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .tint(isSeriesFavorited ? Color.accentColor : .secondary)
                        .accessibilityLabel(isSeriesFavorited ? String(localized: "お気に入り解除") : String(localized: "お気に入り"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Most recently read unfinished volume, else the first unfinished one, else the first volume.
    private func resumeIndex(states: [BookReadingState]) -> Int? {
        var best: (index: Int, date: Date)?
        for (index, state) in states.enumerated() {
            guard let date = state.lastReadDate, !state.isCompleted else { continue }
            if best == nil || date > best!.date {
                best = (index, date)
            }
        }
        if let best { return best.index }
        return states.firstIndex(where: { !$0.isCompleted }) ?? (states.isEmpty ? nil : 0)
    }

    private func toggleSeriesFavorite(states: [BookReadingState]) {
        let shouldFavorite = !states.contains(where: \.isFavorite)
        for state in states where state.isFavorite != shouldFavorite {
            libraryStore.toggleFavorite(bookId: state.id)
        }
    }
}

/// One volume of the series grid. Observes only this volume's reading / download state.
private struct SeriesVolumeTile: View {
    let book: MangaItem
    let seriesName: String
    let volumeIndex: Int
    let totalVolumes: Int
    let palette: ShioriPalette
    let onTap: () -> Void
    let onShowDetail: () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "series-vol-\(book.id)"
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download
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
                        onShowDetail: onShowDetail
                    )
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        Text(conciseVolumeTitle(for: book, seriesName: seriesName))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        BookFavoriteHeart(state: reading, font: .system(size: 9))
                    }
                    SeriesVolumeStatus(state: reading, secondaryColor: palette.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 33, alignment: .topLeading)
            }
        }
    }

    private func conciseVolumeTitle(for book: MangaItem, seriesName: String) -> String {
        let full = book.displayTitle
        if full.hasPrefix(seriesName) {
            let trimmed = full.dropFirst(seriesName.count)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "　-–—:：")))
            if !trimmed.isEmpty {
                if let formattedNum = pureVolumeNumberString(from: trimmed) {
                    return String(localized: "\(formattedNum)巻")
                }
                return trimmed
            }
        }
        if let vol = book.volumeNumber {
            let formatted = vol.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(vol))" : "\(vol)"
            return String(localized: "\(formatted)巻")
        }
        if totalVolumes > 1 && full == seriesName {
            return String(localized: "\(String(volumeIndex + 1))巻")
        }
        return full
    }

    /// Normalizes pure numeric volume suffixes like "2", "02", "(2)", "（２）" into a clean ASCII number string.
    private func pureVolumeNumberString(from raw: String) -> String? {
        let unwrapped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "()（）[]【】#＃ "))
        guard !unwrapped.isEmpty else { return nil }
        let ascii = unwrapped.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? unwrapped
        guard let value = Double(ascii), value > 0, value < 10000 else { return nil }
        return value.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(value))" : ascii
    }
}

/// Page label + thin progress bar of a volume (live `BookReadingState`).
private struct SeriesVolumeStatus: View {
    let state: BookReadingState
    let secondaryColor: Color

    var body: some View {
        if state.totalPages > 0 {
            Text(state.isCompleted ? String(localized: "読了") : "P.\(state.currentPage + 1) / \(state.totalPages)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(secondaryColor)
        } else {
            Text("未読")
                .font(.caption2)
                .foregroundStyle(secondaryColor)
        }
        GeometryReader { barGeo in
            if state.progress > 0 && !state.isCompleted {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(4, barGeo.size.width * state.progress))
                }
            }
        }
        .frame(height: 2.5)
    }
}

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
                            onShowDetail: { detailBook = libraryStore.live(book) }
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
