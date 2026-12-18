import ShioriCore
import SwiftUI

struct SeriesDetailView: View {
    let seriesName: String
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailBook: MangaItem?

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
        sizeClass == .regular ? 5 : 3
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header card aligned cleanly at 16pt with CTA & metadata (no duplicate series title)
                if let primary = resumeBook ?? booksInSeries.first {
                    HStack(alignment: .top, spacing: 14) {
                        BookCoverView(
                            book: primary,
                            bookmarkColor: libraryStore.bookmarks(for: primary.id).first?.ribbonColor,
                            downloadState: downloadManager.state(for: primary)
                        )
                        .frame(width: 82)

                        VStack(alignment: .leading, spacing: 8) {
                            if let author = primary.author, !author.isEmpty {
                                Text(author)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                            }
                            let completed = booksInSeries.filter(\.isCompleted).count
                            Text("全 \(booksInSeries.count) 巻 • 読了 \(completed) 巻")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Button {
                                handleTap(primary)
                            } label: {
                                Label(
                                    primary.currentPage > 0 ? String(localized: "続きから読む") : String(localized: "1巻から読む"),
                                    systemImage: "book.fill"
                                )
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(14)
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
