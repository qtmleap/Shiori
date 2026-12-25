import ShioriCore
import SwiftUI

/// One volume of the series grid. Observes only this volume's reading / download state.
struct SeriesVolumeTile: View {
    let book: MangaItem
    let seriesName: String
    let volumeIndex: Int
    let totalVolumes: Int
    let palette: ShioriPalette
    let onTap: () -> Void
    let onShowDetail: () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition
    @ScaledMetric(relativeTo: .caption2) private var footerHeight: CGFloat = 33

    var body: some View {
        let sourceID = "series-vol-\(book.id)"
        let open = {
            readerTransition?.markSource(sourceID)
            onTap()
        }
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                Button(action: open) {
                    BookCoverView(
                        book: book,
                        readingState: reading,
                        downloadProgress: download,
                    )
                    .shioriReaderZoomSource(id: sourceID)
                }
                .buttonStyle(.plain)
                .bookTileAccessibility(
                    title: book.displayTitle, reading: reading, download: download,
                    isSupported: book.isSupportedFormat, open: open,
                )
                .bookContextMenu(
                    book: book,
                    readingState: reading,
                    downloadProgress: download,
                    libraryStore: libraryStore,
                    onShowDetail: onShowDetail,
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        Text(conciseVolumeTitle(for: book, seriesName: seriesName))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        BookFavoriteHeart(state: reading, font: .caption2)
                    }
                    SeriesVolumeStatus(state: reading, secondaryColor: palette.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: footerHeight, alignment: .topLeading)
                .accessibilityHidden(true)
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
struct SeriesVolumeStatus: View {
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
