import ShioriCore
import SwiftUI

struct DownloadsView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager

    private var downloadedBooks: [MangaItem] {
        libraryStore.books.filter { downloadManager.isDownloaded($0) }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Label("合計", systemImage: "internaldrive.fill")
                    Spacer()
                    let sizeText = ByteCountFormatter.string(fromByteCount: downloadManager.totalDownloadedBytes(), countStyle: .file)
                    Text("\(sizeText)・\(downloadedBooks.count) 冊")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .shioriCardRow(libraryStore.settings.shelfAppearance)
            }

            Section("ダウンロード済み") {
                if downloadedBooks.isEmpty {
                    Text("なし")
                        .foregroundStyle(.secondary)
                        .shioriCardRow(libraryStore.settings.shelfAppearance)
                } else {
                    ForEach(downloadedBooks) { book in
                        Button {
                            onOpenBook(book, nil)
                        } label: {
                            HStack(spacing: 12) {
                                BookCoverView(
                                    book: book,
                                    bookmarkColor: libraryStore.bookmarks(for: book.id).first?.ribbonColor,
                                    downloadState: downloadManager.state(for: book)
                                )
                                .frame(width: 44)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(book.displayTitle)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        if let bytes = book.fileSizeBytes {
                                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        if book.totalPages > 0 {
                                            Text("P.\(book.currentPage + 1) / \(book.totalPages)")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .shioriCardRow(libraryStore.settings.shelfAppearance)
                        .swipeActions {
                            Button(role: .destructive) {
                                downloadManager.deleteDownloadedFile(for: book)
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
        .shioriScreenStyle(libraryStore.settings.shelfAppearance)
    }
}
