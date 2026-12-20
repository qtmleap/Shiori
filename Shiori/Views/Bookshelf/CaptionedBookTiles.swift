import ShioriCore
import SwiftUI

/// Cover + single-line caption tile (Discover / Titles / Author works / See-all grids).
struct CaptionedBookTile: View {
    let book: MangaItem
    let caption: String
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var captionHeight: CGFloat? = nil
    var showsContextMenu: Bool = false
    var zoomSourcePrefix: String = "tile"
    let onTap: () -> Void
    var onShowDetail: () -> Void = {}

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "\(zoomSourcePrefix)-\(book.id)"
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                let cover = BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download,
                    showCloudBadge: showCloudBadge
                )
                .shioriReaderZoomSource(id: sourceID)
                .onTapGesture {
                    readerTransition?.markSource(sourceID)
                    onTap()
                }

                if showsContextMenu {
                    cover.contextMenu {
                        BookContextMenuItems(
                            book: book,
                            readingState: reading,
                            downloadProgress: download,
                            libraryStore: libraryStore,
                            onShowDetail: onShowDetail
                        )
                    }
                } else {
                    cover
                }

                if let captionHeight {
                    captionText.frame(height: captionHeight, alignment: .top)
                } else {
                    captionText
                }
            }
        }
    }

    private var captionText: some View {
        Text(caption)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .lineLimit(1)
    }
}

/// Stacked series cover + "name / n冊" caption (Discover / Titles / Author works / See-all grids).
struct SeriesStackCaptionTile: View {
    let group: MangaSeriesGroup
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var captionHeight: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let rep = group.representativeBook {
                BookStateReader(book: rep) { reading, download in
                    StackedSeriesCardView(
                        group: group,
                        primaryReadingState: reading,
                        primaryDownloadProgress: download,
                        showCloudBadge: showCloudBadge
                    )
                }
            }
            if let captionHeight {
                caption.frame(height: captionHeight, alignment: .top)
            } else {
                caption
            }
        }
    }

    private var caption: some View {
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
                    showCloudBadge: showCloudBadge
                )
            }
        }
    }
}
