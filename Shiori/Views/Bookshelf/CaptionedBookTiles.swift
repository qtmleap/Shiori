import ShioriCore
import SwiftUI

/// Metrics shared by the two captioned tiles, so that their covers stay level next to each other.
private enum CaptionedTileMetrics {
    static let statusHeight: CGFloat = 14
    /// Keeps the caption off the shelf plank below.
    static let bottomPadding: CGFloat = 5
}

/// Cover + two-line caption tile (Discover / Titles / Author works / See-all grids).
struct CaptionedBookTile: View {
    let book: MangaItem
    let caption: String
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var showsContextMenu: Bool = false
    var zoomSourcePrefix: String = "tile"
    let onTap: () -> Void
    var onShowDetail: () -> Void = {}

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition
    @ScaledMetric(relativeTo: .caption2) private var statusHeight = CaptionedTileMetrics.statusHeight

    var body: some View {
        let sourceID = "\(zoomSourcePrefix)-\(book.id)"
        let open = {
            readerTransition?.markSource(sourceID)
            onTap()
        }
        BookStateReader(book: book) { reading, download in
            let tile = Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                        showCloudBadge: showCloudBadge,
                    )
                    .shioriReaderZoomSource(id: sourceID)

                    VStack(alignment: .leading, spacing: 4) {
                        CaptionedTileTitle(text: caption, palette: palette)
                        BookTileProgressBar(state: reading, showsCompletedLabel: true)
                            .frame(minHeight: statusHeight, alignment: .top)
                    }
                }
                .padding(.bottom, CaptionedTileMetrics.bottomPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .bookTileAccessibility(
                title: book.displayTitle, reading: reading, download: download,
                isSupported: book.isSupportedFormat, open: open,
            )

            if showsContextMenu {
                tile.bookContextMenu(
                    book: book,
                    readingState: reading,
                    downloadProgress: download,
                    libraryStore: libraryStore,
                    onShowDetail: onShowDetail,
                )
            } else {
                tile
            }
        }
    }
}

/// Stacked series cover, full-width name and volume count (Discover / Titles / Author works / See-all grids).
struct SeriesStackCaptionTile: View {
    let group: MangaSeriesGroup
    let palette: ShioriPalette
    var showCloudBadge: Bool = true

    @ScaledMetric(relativeTo: .caption2) private var statusHeight = CaptionedTileMetrics.statusHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let rep = group.representativeBook {
                BookStateReader(book: rep) { reading, download in
                    StackedSeriesCardView(
                        group: group,
                        primaryReadingState: reading,
                        primaryDownloadProgress: download,
                        showCloudBadge: showCloudBadge,
                    )
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                CaptionedTileTitle(text: group.name, palette: palette)
                Text("\(group.books.count)冊")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                    .frame(minHeight: statusHeight, alignment: .top)
            }
        }
        .padding(.bottom, CaptionedTileMetrics.bottomPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(group.name)、全\(group.books.count)冊")
    }
}

private struct CaptionedTileTitle: View {
    let text: String
    let palette: ShioriPalette

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .lineLimit(2, reservesSpace: true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Classic Japanese bookmark ribbon silhouette (しおり紐).
struct ShioriRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.45))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Stacked series cover card inspired by iBunkoHD's book stack (スタック表示).
/// Observes only the representative volume's `BookReadingState` / `BookDownloadProgress`.
struct StackedSeriesCardView: View {
    let group: MangaSeriesGroup
    let primaryReadingState: BookReadingState?
    let primaryDownloadProgress: BookDownloadProgress?
    var showCloudBadge: Bool = true

    var body: some View {
        ZStack {
            if group.books.count > 1 {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(white: 0.88))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.18), lineWidth: 0.7))
                    .aspectRatio(0.70, contentMode: .fit)
                    .offset(x: 5, y: -5)
                    .rotationEffect(.degrees(1.8))

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(white: 0.94))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.16), lineWidth: 0.7))
                    .aspectRatio(0.70, contentMode: .fit)
                    .offset(x: 2.5, y: -2.5)
                    .rotationEffect(.degrees(0.9))
            }

            if let rep = group.representativeBook {
                BookCoverView(
                    book: rep,
                    readingState: primaryReadingState,
                    downloadProgress: primaryDownloadProgress,
                    showCloudBadge: showCloudBadge,
                )
            }
        }
    }
}
