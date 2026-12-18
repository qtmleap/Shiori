import ShioriCore
import SwiftUI

struct SeriesDetailView: View {
    let seriesName: String
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var booksInSeries: [MangaItem] {
        libraryStore.books
            .filter { $0.displaySeriesName == seriesName }
            .sorted { lhs, rhs in
                if let lv = lhs.volumeNumber, let rv = rhs.volumeNumber, lv != rv {
                    return lv < rv
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    private var resumeBook: MangaItem? {
        booksInSeries
            .filter { $0.lastReadDate != nil && !$0.isCompleted }
            .sorted { ($0.lastReadDate ?? .distantPast) > ($1.lastReadDate ?? .distantPast) }
            .first
            ?? booksInSeries.first(where: { !$0.isCompleted })
            ?? booksInSeries.first
    }

    private var gridColumnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: isRegularWidth)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header card aligned cleanly at 16pt with tappable Author, metadata, compact CTA & Favorite button
                if let primary = resumeBook ?? booksInSeries.first {
                    HStack(alignment: .top, spacing: isRegularWidth ? 18 : 14) {
                        BookCoverView(
                            book: primary,
                            bookmarkColor: libraryStore.bookmarks(for: primary.id).first?.ribbonColor,
                            downloadState: downloadManager.state(for: primary)
                        )
                        .frame(width: isRegularWidth ? 108 : 82)

                        VStack(alignment: .leading, spacing: 8) {
                            let authors = primary.normalizedAuthors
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
                                            .foregroundStyle(.secondary)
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
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            let completed = booksInSeries.filter(\.isCompleted).count
                            Text("全 \(booksInSeries.count) 巻 • 読了 \(completed) 巻")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Spacer(minLength: 4)

                            HStack(spacing: 10) {
                                Button {
                                    handleTap(primary)
                                } label: {
                                    Label(
                                        (primary.currentPage > 0 || primary.lastReadDate != nil)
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

                                let isSeriesFavorited = booksInSeries.contains(where: \.isFavorite)
                                Button {
                                    toggleSeriesFavorite()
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
                    .frame(maxWidth: isRegularWidth ? 640 : .infinity, alignment: .leading)
                    .padding(isRegularWidth ? 18 : 14)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                }

                // 3-column fixed grid left-aligned with header at 16pt
                let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(booksInSeries) { book in
                        VStack(alignment: .leading, spacing: 6) {
                            BookCoverView(
                                book: book,
                                bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                                downloadState: downloadManager.state(for: book)
                            )
                            .onTapGesture { handleTap(book) }
                            .contextMenu {
                                Button { detailBook = book } label: {
                                    Label("詳細", systemImage: "info.circle")
                                }
                                Button { libraryStore.toggleFavorite(bookId: book.id) } label: {
                                    Label(book.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"), systemImage: book.isFavorite ? "heart.slash" : "heart")
                                }
                                if book.source == .jellyfin && !downloadManager.isDownloaded(book) {
                                    Button { libraryStore.downloadBook(book) } label: {
                                        Label("ダウンロード", systemImage: "arrow.down.circle")
                                    }
                                }
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 3) {
                                    Text(conciseVolumeTitle(for: book))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    if book.isFavorite {
                                        Image(systemName: "heart.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                if book.totalPages > 0 {
                                    Text(book.isCompleted ? String(localized: "読了") : "P.\(book.currentPage + 1) / \(book.totalPages)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("未読")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                GeometryReader { barGeo in
                                    if book.progress > 0 && !book.isCompleted {
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.primary.opacity(0.10))
                                            Capsule().fill(Color.accentColor)
                                                .frame(width: max(4, barGeo.size.width * book.progress))
                                        }
                                    }
                                }
                                .frame(height: 2.5)
                            }
                            .frame(maxWidth: .infinity, minHeight: 33, alignment: .topLeading)
                        }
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
            let downloadable = booksInSeries.filter { $0.source == .jellyfin && !downloadManager.isDownloaded($0) }
            if !downloadable.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            for b in downloadable { libraryStore.downloadBook(b) }
                        } label: {
                            Label("全\(downloadable.count)巻をダウンロード", systemImage: "arrow.down.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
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

    private func conciseVolumeTitle(for book: MangaItem) -> String {
        let full = book.displayTitle
        if full.hasPrefix(seriesName) {
            let trimmed = full.dropFirst(seriesName.count)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "　-–—:：")))
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let vol = book.volumeNumber {
            let formatted = vol.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(vol))" : "\(vol)"
            return String(localized: "\(formatted)巻")
        }
        return full
    }

    private func toggleSeriesFavorite() {
        let shouldFavorite = !booksInSeries.contains(where: \.isFavorite)
        for book in booksInSeries where book.isFavorite != shouldFavorite {
            libraryStore.toggleFavorite(bookId: book.id)
        }
    }

    private func handleTap(_ book: MangaItem) {
        if downloadManager.isDownloaded(book) {
            onOpenBook(book, nil)
        } else if book.source == .jellyfin {
            libraryStore.downloadBook(book)
        } else {
            detailBook = book
        }
    }
}

/// Shows all series and standalone books by a given author in a 3-column shelf grid.
struct AuthorWorksView: View {
    let authorName: String
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailBook: MangaItem?
    @State private var availableWidth: CGFloat = 0

    private var isRegularWidth: Bool {
        sizeClass == .regular
    }

    private var appearance: ShelfAppearance {
        libraryStore.settings.shelfAppearance
    }

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    private var authorBooks: [MangaItem] {
        let unknownAuthor = ShioriL10n.text("作者不明")
        if authorName == unknownAuthor {
            return libraryStore.books.filter { $0.normalizedAuthors.isEmpty }
        }
        let targetKey = MangaItem.authorGroupingKey(for: authorName)
        return libraryStore.books.filter { book in
            book.normalizedAuthors.contains { MangaItem.authorGroupingKey(for: $0) == targetKey }
        }
    }

    private var seriesGroups: [MangaSeriesGroup] {
        libraryStore.groupIntoSeries(authorBooks)
    }

    private var gridColumnCount: Int {
        ShioriLayout.columnCount(for: availableWidth, isRegular: sizeClass == .regular)
    }

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(seriesGroups) { group in
                    if group.books.count > 1, let rep = group.representativeBook {
                        NavigationLink {
                            SeriesDetailView(seriesName: group.name, onOpenBook: onOpenBook)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                StackedSeriesCardView(
                                    group: group,
                                    primaryBookmarkColor: libraryStore.bookmarks(for: rep.id).first?.ribbonColor,
                                    primaryDownloadState: downloadManager.state(for: rep)
                                )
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
                            }
                        }
                        .buttonStyle(.plain)
                    } else if let book = group.books.first {
                        VStack(alignment: .leading, spacing: 6) {
                            BookCoverView(
                                book: book,
                                bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                                downloadState: downloadManager.state(for: book)
                            )
                            .onTapGesture { handleTap(book) }
                            .contextMenu {
                                Button { detailBook = book } label: {
                                    Label("詳細", systemImage: "info.circle")
                                }
                                Button { libraryStore.toggleFavorite(bookId: book.id) } label: {
                                    Label(book.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"), systemImage: book.isFavorite ? "heart.slash" : "heart")
                                }
                                if book.source == .jellyfin && !downloadManager.isDownloaded(book) {
                                    Button { libraryStore.downloadBook(book) } label: {
                                        Label("ダウンロード", systemImage: "arrow.down.circle")
                                    }
                                }
                            }
                            Text(book.displayTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                        }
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
        if downloadManager.isDownloaded(book) {
            onOpenBook(book, nil)
        } else if book.source == .jellyfin {
            libraryStore.downloadBook(book)
        } else {
            detailBook = book
        }
    }
}
