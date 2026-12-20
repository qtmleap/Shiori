import ShioriCore
import SwiftUI

struct DownloadsView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager

    /// Uses `hasLocalFile` (tracks only `localFilesRevision`), so download progress ticks never re-filter the list.
    private var downloadedBooks: [MangaItem] {
        catalog.books.filter { downloadManager.hasLocalFile($0) }
    }

    var body: some View {
        let downloadedBooks = downloadedBooks
        let appearance = settingsStore.shelfAppearance
        List {
            Section {
                HStack {
                    Label("合計", systemImage: "internaldrive.fill")
                    Spacer()
                    let sizeText = ByteCountFormatter.string(fromByteCount: downloadManager.downloadedBytes, countStyle: .file)
                    Text("\(sizeText)・\(downloadedBooks.count) 冊")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .shioriCardRow(appearance)
            }

            Section("ダウンロード済み") {
                if downloadedBooks.isEmpty {
                    Text("なし")
                        .foregroundStyle(.secondary)
                        .shioriCardRow(appearance)
                } else {
                    ForEach(downloadedBooks) { book in
                        Button {
                            onOpenBook(libraryStore.live(book), nil)
                        } label: {
                            DownloadedBookRow(book: book)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .shioriCardRow(appearance)
                        .swipeActions {
                            Button(role: .destructive) {
                                libraryStore.deleteDownloadedFile(for: libraryStore.live(book))
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("ダウンロード")
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
    }
}

/// One downloaded book. Observes only this book's `BookReadingState` / `BookDownloadProgress`.
private struct DownloadedBookRow: View {
    let book: MangaItem

    var body: some View {
        BookStateReader(book: book) { reading, download in
            HStack(spacing: 12) {
                BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download,
                )
                .frame(width: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(book.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    DownloadedBookDetails(
                        fileSizeBytes: book.fileSizeBytes,
                        optimizedQuality: book.optimizedQuality,
                        reading: reading,
                    )
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

private struct DownloadedBookDetails: View {
    let fileSizeBytes: Int64?
    let optimizedQuality: DownloadQuality?
    let reading: BookReadingState

    var body: some View {
        HStack(spacing: 8) {
            if let bytes = fileSizeBytes {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if optimizedQuality != nil && optimizedQuality != .original {
                Text("最適化済み")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
            if reading.totalPages > 0 {
                Text("P.\(reading.currentPage + 1) / \(reading.totalPages)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
