import ShioriCore
import SwiftUI

// MARK: - Bookshelf Tiles (per-book observation lives here, never in `BookshelfView.body`)

struct ContinueReadingCard: View {
    let book: MangaItem
    let isRegularWidth: Bool
    let palette: ShioriPalette
    let onTap: () -> Void

    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "continue-\(book.id)"
        BookStateReader(book: book) { reading, download in
            Button {
                readerTransition?.markSource(sourceID)
                onTap()
            } label: {
                HStack(spacing: 14) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                    )
                    .frame(width: isRegularWidth ? 60 : 52)
                    .shioriReaderZoomSource(id: sourceID)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(palette.primaryText)
                        ContinueReadingProgress(state: reading)
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}

/// Page label, percentage and progress bar of a continue-reading card (live `BookReadingState`).
struct ContinueReadingProgress: View {
    let state: BookReadingState

    var body: some View {
        HStack {
            Text("P.\(state.currentPage + 1) / \(max(state.totalPages, 1))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(Int(state.progress * 100))%")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(Color.accentColor)
        }
        ProgressView(value: state.progress)
            .tint(Color.accentColor)
    }
}

struct ShelfListRow: View {
    let book: MangaItem
    let palette: ShioriPalette
    let onTap: () -> Void
    let onShowDetail: () -> Void

    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "list-\(book.id)"
        BookStateReader(book: book) { reading, download in
            HStack(spacing: 12) {
                BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download,
                )
                .frame(width: 52)
                .shioriReaderZoomSource(id: sourceID)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(book.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2)
                        BookFavoriteHeart(state: reading, font: .caption2)
                    }
                    if let author = book.author, !author.isEmpty {
                        Text(author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ShelfListRowStatus(reading: reading, download: download)
                }
                Spacer()
                Button {
                    onShowDetail()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture {
                readerTransition?.markSource(sourceID)
                onTap()
            }
        }
    }
}

struct ShelfListRowStatus: View {
    let reading: BookReadingState
    let download: BookDownloadProgress

    var body: some View {
        HStack(spacing: 8) {
            if reading.totalPages > 0 {
                Text("P.\(reading.currentPage + 1) / \(reading.totalPages)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if download.state.isDownloaded {
                Label("DL済", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
