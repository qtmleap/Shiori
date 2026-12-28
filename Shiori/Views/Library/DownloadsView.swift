import ShioriCore
import SwiftUI

struct DownloadsView: View {
    let onOpenBook: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @State private var activeDownloads: [MangaItem] = []
    @State private var deletionTarget: MangaItem?
    @State private var confirmingDeleteDownload = false
    @State private var confirmingRemove = false

    /// Changes whenever a download starts or ends, but not with its progress.
    private struct ActivityKey: Equatable {
        let activeCount: Int
        let localFilesRevision: Int
    }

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
                    let sizeText = ByteSizeText.file(downloadManager.downloadedBytes)
                    Text("\(sizeText)・\(downloadedBooks.count) 冊")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .shioriCardRow(appearance)
            }

            if !activeDownloads.isEmpty {
                Section("ダウンロード中") {
                    ForEach(activeDownloads) { book in
                        ActiveDownloadRow(book: book, progress: downloadManager.progress(for: book))
                            .shioriCardRow(appearance)
                    }
                }
            }

            Section("ダウンロード済み") {
                if downloadedBooks.isEmpty {
                    Text("なし")
                        .foregroundStyle(.secondary)
                        .shioriCardRow(appearance)
                } else {
                    ForEach(downloadedBooks) { book in
                        Button {
                            onOpenBook(book, nil)
                        } label: {
                            DownloadedBookRow(book: book)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .shioriCardRow(appearance)
                        .swipeActions(allowsFullSwipe: false) {
                            // No destructive role: it would take the row away before anything is confirmed.
                            Button {
                                requestDeletion(of: book)
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                    }
                }
            }
        }
        .shioriReadableScrollWidth()
        .navigationTitle("ダウンロード")
        .navigationBarTitleDisplayMode(.inline)
        .shioriScreenStyle(appearance)
        .deleteDownloadConfirmation(isPresented: $confirmingDeleteDownload) {
            if let deletionTarget {
                libraryStore.deleteDownloadedFile(for: deletionTarget)
            }
        }
        .removeFromLibraryConfirmation(isPresented: $confirmingRemove) {
            if let deletionTarget {
                libraryStore.removeLocalBook(deletionTarget)
            }
        }
        // Collected outside `body`, which would otherwise follow the progress of every book in the library.
        .onChange(of: activityKey, initial: true) { _, key in
            activeDownloads = key.activeCount == 0
                ? []
                : catalog.books.filter { downloadManager.progress(for: $0).isDownloading }
        }
    }

    /// The file of a local book is the book itself; a Jellyfin book only loses its downloaded copy.
    private func requestDeletion(of book: MangaItem) {
        deletionTarget = book
        if LibraryStore.canRemoveFromLibrary(book) {
            confirmingRemove = true
        } else {
            confirmingDeleteDownload = true
        }
    }

    private var activityKey: ActivityKey {
        ActivityKey(
            activeCount: downloadManager.activeDownloadCount, localFilesRevision: downloadManager.localFilesRevision,
        )
    }
}

/// A book that is being downloaded, with its progress and a way to cancel.
private struct ActiveDownloadRow: View {
    let book: MangaItem
    let progress: BookDownloadProgress

    @Environment(\.bookOpener) private var bookOpener

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(book: book)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 6) {
                Text(book.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                ProgressView(value: progress.fraction)
                    .tint(Color.accentColor)
            }
            Button("キャンセル") {
                bookOpener?.cancelDownload(bookId: book.id)
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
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
                    usesCompactBadge: true,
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
                Text(ByteSizeText.file(bytes))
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
