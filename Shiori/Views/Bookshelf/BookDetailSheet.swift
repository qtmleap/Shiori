import ShioriCore
import SwiftUI

struct BookDetailSheet: View {
    let book: MangaItem
    let onRead: (MangaItem, Int?) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // O(1) live lookups: catalog metadata / shelves from the catalog, progress from `BookReadingState`.
        let liveBook = libraryStore.live(book)
        let reading = readingStore.state(for: liveBook)
        let download = downloadManager.progress(for: liveBook)
        let isDownloaded = download.state.isDownloaded
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        BookCoverView(
                            book: liveBook,
                            readingState: reading,
                            downloadProgress: download,
                        )
                        .frame(width: 108)

                        VStack(alignment: .leading, spacing: 8) {
                            Text(liveBook.displayTitle)
                                .font(.headline)
                            if let author = liveBook.author, !author.isEmpty {
                                Label(author, systemImage: "person.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if reading.totalPages > 0 {
                                Text("\(reading.totalPages)ページ")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let bytes = liveBook.fileSizeBytes {
                                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: reading.progress)
                                .tint(Color.accentColor)
                            Text(reading
                                .isCompleted ? String(localized: "読了済み") :
                                String(localized: "読書進捗: \(Int(reading.progress * 100))%"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    if isDownloaded {
                        Button {
                            dismiss()
                            onRead(libraryStore.live(book), nil)
                        } label: {
                            Label(
                                reading
                                    .currentPage > 0 ? String(localized: "続きから読む (P.\(reading.currentPage + 1))") :
                                    String(localized: "最初から読む"),
                                systemImage: "book.fill",
                            )
                            .font(.headline)
                        }
                    } else if liveBook.source == .jellyfin {
                        Button {
                            libraryStore.downloadBook(libraryStore.live(book))
                        } label: {
                            Label("ダウンロード", systemImage: "arrow.down.circle.fill")
                                .font(.headline)
                        }
                    }

                    Button {
                        libraryStore.toggleFavorite(bookId: liveBook.id)
                    } label: {
                        Label(
                            reading.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"),
                            systemImage: reading.isFavorite ? "heart.slash" : "heart",
                        )
                    }
                }

                if let overview = liveBook.overview, !overview.isEmpty {
                    Section("あらすじ・概要") {
                        Text(overview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("カスタム本棚") {
                    ForEach(catalog.shelves) { shelf in
                        let included = liveBook.shelfIds.contains(shelf.id)
                        Button {
                            libraryStore.toggleBook(liveBook.id, inShelf: shelf.id)
                        } label: {
                            HStack {
                                Label(shelf.displayName, systemImage: shelf.iconName)
                                Spacer()
                                if included {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }

                let bookMarks = readingStore.bookmarks(forBookId: liveBook.id)
                if !bookMarks.isEmpty {
                    Section("挟んでいるしおり (\(bookMarks.count))") {
                        ForEach(bookMarks) { mark in
                            Button {
                                dismiss()
                                onRead(libraryStore.live(book), mark.pageIndex)
                            } label: {
                                HStack(spacing: 10) {
                                    ShioriRibbonShape()
                                        .fill(mark.ribbonColor.color)
                                        .frame(width: 12, height: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mark.note.isEmpty ? String(localized: "しおり (\(mark.pageLabel))") : mark.note)
                                            .font(.subheadline.weight(.medium))
                                        Text(mark.pageLabel)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }

                Section("管理") {
                    if isDownloaded && liveBook.source == .jellyfin {
                        Button(role: .destructive) {
                            libraryStore.deleteDownloadedFile(for: libraryStore.live(book))
                        } label: {
                            Label("キャッシュ削除", systemImage: "trash")
                        }
                    }
                    Button(role: .destructive) {
                        libraryStore.deleteBook(liveBook)
                        dismiss()
                    } label: {
                        Label("本棚から削除", systemImage: "trash.fill")
                    }
                }
            }
            .navigationTitle("書籍詳細")
            .navigationBarTitleDisplayMode(.inline)
            .shioriSheetStyle(settingsStore.shelfAppearance)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
    }
}
