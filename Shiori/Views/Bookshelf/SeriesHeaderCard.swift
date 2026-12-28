import ShioriCore
import SwiftUI

/// Series header: resume target, author links, counts, CTA and series favorite.
/// Reads the volumes' live `BookReadingState`s here, so page turns only refresh this card.
struct SeriesHeaderCard: View {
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
                    showCloudBadge: false,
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

                    SeriesOverallProgressBar(books: books)
                        .frame(maxWidth: 420)
                        .accessibilityLabel("シリーズの進捗")

                    Spacer(minLength: 4)

                    HStack(spacing: 10) {
                        Button {
                            readerTransition?.markSource(headerSourceID)
                            onTapBook(primary)
                        } label: {
                            Label(
                                SeriesResumeLabel.text(
                                    volumeNumber: primary.volumeNumber,
                                    // The primary volume is only a finished one when all of them are.
                                    isStarted: !primaryState.isCompleted
                                        && (primaryState.currentPage > 0 || primaryState.lastReadDate != nil),
                                ),
                                systemImage: "book.fill",
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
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
        if let best {
            return best.index
        }
        return states.firstIndex(where: { !$0.isCompleted }) ?? (states.isEmpty ? nil : 0)
    }

    private func toggleSeriesFavorite(states: [BookReadingState]) {
        let shouldFavorite = !states.contains(where: \.isFavorite)
        for state in states where state.isFavorite != shouldFavorite {
            libraryStore.toggleFavorite(bookId: state.id)
        }
    }
}
