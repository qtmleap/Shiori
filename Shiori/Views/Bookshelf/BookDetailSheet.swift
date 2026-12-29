import ShioriCore
import SwiftUI

struct BookDetailSheet: View {
    let book: MangaItem

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(CatalogStore.self) private var catalog
    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DownloadManager.self) private var downloadManager
    @Environment(\.bookOpener) private var bookOpener
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingMarkAsUnread = false
    @State private var confirmingDeleteDownload = false
    @State private var confirmingRemove = false
    /// Errors of this sheet; the app's toasts are hidden behind it.
    @State private var sheetToasts = AppToastCenter()

    var body: some View {
        // O(1) live lookups: catalog metadata / shelves from the catalog, progress from `BookReadingState`.
        let liveBook = libraryStore.live(book)
        let reading = readingStore.state(for: liveBook)
        let download = downloadManager.progress(for: liveBook)
        let isDownloaded = download.state.isDownloaded
        let percent = ReadingProgressMath.displayPercent(progress: reading.progress, isCompleted: reading.isCompleted)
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
                                Text(ByteSizeText.file(bytes))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: reading.progress)
                                .tint(Color.accentColor)
                            Text(reading
                                .isCompleted ? String(localized: "読了済み") :
                                String(localized: "読書進捗: \(percent)%"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    if isDownloaded {
                        Button {
                            read()
                        } label: {
                            Label(
                                reading
                                    .currentPage > 0 ? String(localized: "続きから読む (P.\(reading.currentPage + 1))") :
                                    String(localized: "最初から読む"),
                                systemImage: "book.fill",
                            )
                            .font(.headline)
                        }
                    } else if case let .downloading(fraction) = download.state {
                        downloadProgressRow(fraction)
                    } else if liveBook.source == .jellyfin, !liveBook.isSupportedFormat {
                        Button {} label: {
                            Label(UnsupportedFormatFeedback.message(for: liveBook), systemImage: "icloud.slash")
                        }
                        .disabled(true)
                    } else if liveBook.source == .jellyfin, !libraryStore.jellyfinClient.canDownloadBooks {
                        Button {} label: {
                            Label(
                                libraryStore.jellyfinClient.isAuthenticationExpired
                                    ? String(localized: "認証の有効期限が切れました")
                                    : String(localized: "Jellyfin サーバーに接続していません"),
                                systemImage: "icloud.slash",
                            )
                        }
                        .disabled(true)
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

                    if !reading.isUnread {
                        Button(role: .destructive) {
                            confirmingMarkAsUnread = true
                        } label: {
                            Label("未読に戻す", systemImage: "arrow.counterclockwise")
                        }
                        .markAsUnreadConfirmation(isPresented: $confirmingMarkAsUnread) {
                            libraryStore.markAsUnread(bookId: liveBook.id)
                        }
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
                                read(page: mark.pageIndex, chapterProgress: mark.chapterProgress)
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

                managementSection(liveBook, isDownloaded: isDownloaded)
            }
            .navigationTitle("書籍詳細")
            .navigationBarTitleDisplayMode(.inline)
            .shioriSheetStyle(settingsStore.shelfAppearance)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("bookDetail.done")
                }
            }
            // A failed re-download keeps the old file readable, so the rows stay as they are.
            .onChange(of: download.lastErrorMessage, initial: true) { _, message in
                if let message {
                    sheetToasts.show(message, isError: true)
                }
            }
            // The library switched to another account or was erased.
            .onChange(of: libraryStore.activeSessionRevision) { _, _ in
                if libraryStore.activeBook(id: book.id) == nil {
                    dismiss()
                }
            }
        }
        .appToastOverlay(sheetToasts)
    }

    private func downloadProgressRow(_ fraction: Double) -> some View {
        HStack(spacing: 12) {
            ProgressView(value: fraction)
                .tint(Color.accentColor)
                .accessibilityLabel("ダウンロード中…")
            Button("キャンセル") {
                bookOpener?.cancelDownload(bookId: book.id)
            }
            .buttonStyle(.borderless)
        }
    }

    /// Jellyfin manages its own catalog, so only the downloaded copy of its books can be deleted here.
    @ViewBuilder
    private func managementSection(_ liveBook: MangaItem, isDownloaded: Bool) -> some View {
        if LibraryStore.canRemoveFromLibrary(liveBook) {
            Section("管理") {
                Button(role: .destructive) {
                    confirmingRemove = true
                } label: {
                    Label("本棚から削除", systemImage: "trash.fill")
                }
                .accessibilityIdentifier("bookDetail.removeFromLibrary")
                .removeFromLibraryConfirmation(isPresented: $confirmingRemove) {
                    // Stays open on failure, to show why.
                    if libraryStore.removeLocalBook(liveBook) {
                        dismiss()
                    }
                }
            }
        } else if isDownloaded {
            Section("管理") {
                Button(role: .destructive) {
                    confirmingDeleteDownload = true
                } label: {
                    Label("ダウンロードファイルを削除", systemImage: "trash")
                }
                .deleteDownloadConfirmation(isPresented: $confirmingDeleteDownload) {
                    libraryStore.deleteDownloadedFile(for: liveBook)
                }
            }
        }
    }

    private func read(page: Int? = nil, chapterProgress: Double? = nil) {
        dismiss()
        bookOpener?.open(bookId: book.id, page: page, chapterProgress: chapterProgress)
    }
}
