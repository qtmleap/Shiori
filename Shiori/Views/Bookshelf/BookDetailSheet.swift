import ShioriCore
import SwiftUI

struct BookDetailSheet: View {
    let book: MangaItem
    let onRead: (MangaItem, Int?) -> Void

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadManager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    private var liveBook: MangaItem {
        libraryStore.books.first(where: { $0.id == book.id }) ?? book
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        BookCoverView(
                            book: liveBook,
                            bookmarkColor: libraryStore.bookmarks(for: liveBook.id).first?.ribbonColor,
                            downloadState: downloadManager.state(for: liveBook)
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
                            if liveBook.totalPages > 0 {
                                Text("\(liveBook.totalPages)ページ")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let bytes = liveBook.fileSizeBytes {
                                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: liveBook.progress)
                                .tint(Color.accentColor)
                            Text(liveBook.isCompleted ? String(localized: "読了済み") : String(localized: "読書進捗: \(Int(liveBook.progress * 100))%"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    if downloadManager.isDownloaded(liveBook) {
                        Button {
                            dismiss()
                            onRead(liveBook, nil)
                        } label: {
                            Label(liveBook.currentPage > 0 ? String(localized: "続きから読む (P.\(liveBook.currentPage + 1))") : String(localized: "最初から読む"), systemImage: "book.fill")
                                .font(.headline)
                        }
                    } else if liveBook.source == .jellyfin {
                        Button {
                            libraryStore.downloadBook(liveBook)
                        } label: {
                            Label("ダウンロード", systemImage: "arrow.down.circle.fill")
                                .font(.headline)
                        }
                    }

                    Button {
                        libraryStore.toggleFavorite(bookId: liveBook.id)
                    } label: {
                        Label(
                            liveBook.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"),
                            systemImage: liveBook.isFavorite ? "heart.slash" : "heart"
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
                    ForEach(libraryStore.shelves) { shelf in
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

                let bookMarks = libraryStore.bookmarks(for: liveBook.id)
                if !bookMarks.isEmpty {
                    Section("挟んでいるしおり (\(bookMarks.count))") {
                        ForEach(bookMarks) { mark in
                            Button {
                                dismiss()
                                onRead(liveBook, mark.pageIndex)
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
                    if downloadManager.isDownloaded(liveBook) && liveBook.source == .jellyfin {
                        Button(role: .destructive) {
                            downloadManager.deleteDownloadedFile(for: liveBook)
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
            .shioriSheetStyle(libraryStore.settings.shelfAppearance)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
        }
    }
}
