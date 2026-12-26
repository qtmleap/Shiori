import ShioriCore
import SwiftUI

/// Cover + single-line caption tile (Discover / Titles / Author works / See-all grids).
struct CaptionedBookTile: View {
    let book: MangaItem
    let caption: String
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var captionHeight: CGFloat?
    var showsContextMenu: Bool = false
    var zoomSourcePrefix: String = "tile"
    let onTap: () -> Void
    var onShowDetail: () -> Void = {}

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition
    @ScaledMetric(relativeTo: .caption2) private var captionScale: CGFloat = 100

    var body: some View {
        let sourceID = "\(zoomSourcePrefix)-\(book.id)"
        let open = {
            readerTransition?.markSource(sourceID)
            onTap()
        }
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                let cover = Button(action: open) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                        showCloudBadge: showCloudBadge,
                    )
                    .shioriReaderZoomSource(id: sourceID)
                }
                .buttonStyle(.plain)
                .bookTileAccessibility(
                    title: book.displayTitle, reading: reading, download: download,
                    isSupported: book.isSupportedFormat, open: open,
                )

                if showsContextMenu {
                    cover.bookContextMenu(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                        libraryStore: libraryStore,
                        onShowDetail: onShowDetail,
                    )
                } else {
                    cover
                }

                // `captionHeight` is a floor at the default text size; the two-line caption sets the real height.
                captionText
                    .frame(minHeight: captionHeight.map { $0 * captionScale / 100 }, alignment: .top)
                    .accessibilityHidden(caption == book.displayTitle)
            }
        }
    }

    private var captionText: some View {
        Text(caption)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .lineLimit(2, reservesSpace: true)
    }
}

/// Stacked series cover + "name / n冊" caption (Discover / Titles / Author works / See-all grids).
struct SeriesStackCaptionTile: View {
    let group: MangaSeriesGroup
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var captionHeight: CGFloat?

    @ScaledMetric(relativeTo: .caption2) private var captionScale: CGFloat = 100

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
            caption.frame(minHeight: captionHeight.map { $0 * captionScale / 100 }, alignment: .top)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(group.name)、全\(group.books.count)冊")
    }

    private var caption: some View {
        HStack(alignment: .top, spacing: 4) {
            Text(group.name)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(2, reservesSpace: true)
            Spacer(minLength: 2)
            Text("\(group.books.count)冊")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(palette.secondaryText)
        }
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
