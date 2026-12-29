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
                        usesCompactBadge: true,
                    )
                    .frame(width: isRegularWidth ? 60 : 52)
                    .shioriReaderZoomSource(id: sourceID)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(palette.primaryText)
                        ContinueReadingProgress(state: reading, secondaryColor: palette.secondaryText)
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.tertiaryText)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bookshelf.continue.\(book.id)")
        }
    }
}

/// Page label, percentage and progress bar of a continue-reading card (live `BookReadingState`).
struct ContinueReadingProgress: View {
    let state: BookReadingState
    var secondaryColor: Color = .secondary

    var body: some View {
        let label = ReadingProgressLabel(state: state)
        HStack {
            Text(label.text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(secondaryColor)
            Spacer()
            if let percent = label.trailingPercentText {
                Text(percent)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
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
        let open = {
            readerTransition?.markSource(sourceID)
            onTap()
        }
        BookStateReader(book: book) { reading, download in
            HStack(spacing: 12) {
                // The detail button stays a sibling: buttons must not nest.
                Button(action: open) {
                    HStack(spacing: 12) {
                        BookCoverView(
                            book: book,
                            readingState: reading,
                            downloadProgress: download,
                            usesCompactBadge: true,
                        )
                        .frame(width: 52)
                        .shioriReaderZoomSource(id: sourceID)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text(book.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                BookFavoriteHeart(state: reading, font: .caption2)
                            }
                            if let author = book.author, !author.isEmpty {
                                Text(author)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            ShelfListRowStatus(
                                reading: reading, download: download, secondaryColor: palette.secondaryText,
                                isSupported: book.isSupportedFormat,
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .bookTileAccessibility(
                    title: book.title, reading: reading, download: download,
                    isSupported: book.isSupportedFormat, open: open,
                )
                .accessibilityIdentifier("bookshelf.book.\(book.id)")

                Button {
                    onShowDetail()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(palette.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("詳細")
                .accessibilityIdentifier("bookshelf.book.\(book.id).detail")
            }
            .padding(10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

struct ShelfListRowStatus: View {
    let reading: BookReadingState
    let download: BookDownloadProgress
    var secondaryColor: Color = .secondary
    var isSupported: Bool = true

    var body: some View {
        HStack(spacing: 8) {
            Text(ReadingProgressLabel(state: reading).text)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(secondaryColor)
            if download.state.isDownloaded {
                Label("DL済", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(secondaryColor)
            } else if !isSupported {
                Label("非対応の形式", systemImage: "icloud.slash")
                    .font(.caption2)
                    .foregroundStyle(secondaryColor)
            }
        }
    }
}
