import ShioriCore
import SwiftUI

/// Bookmark ribbon. Observes only `state.bookmarkColor`.
struct BookmarkRibbonBadge: View {
    let state: BookReadingState

    var body: some View {
        if let ribbon = state.bookmarkColor {
            ShioriRibbonShape()
                .fill(ribbon.color)
                .frame(width: 14, height: 24)
                .shadow(color: .black.opacity(0.3), radius: 1.5, x: 0, y: 1.5)
                .padding(.trailing, 7)
                .offset(y: -1)
        }
    }
}

/// Download state badge. Observes only this book's `BookDownloadProgress`.
struct DownloadStateBadge: View {
    let progress: BookDownloadProgress
    /// `true` when the cloud-only badge may be shown (caller folds in `book.source == .jellyfin`).
    let showCloudBadge: Bool
    /// `false` marks a cloud book that cannot be downloaded.
    var isSupported: Bool = true
    /// For thumbnails, which the regular badge would cover too much of.
    var isCompact: Bool = false

    private var diameter: CGFloat {
        isCompact ? 15 : 22
    }

    var body: some View {
        switch progress.state {
            case let .downloading(fraction):
                ZStack {
                    Circle().fill(.black.opacity(0.72))
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(.white, style: StrokeStyle(lineWidth: isCompact ? 1.5 : 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(isCompact ? 2.5 : 3)
                }
                .frame(width: diameter, height: diameter)
            case .notDownloaded where showCloudBadge:
                symbol(isSupported ? "icloud.and.arrow.down" : "icloud.slash", color: .white, backing: 0.62)
            case .failed:
                symbol("exclamationmark.triangle.fill", color: .yellow, backing: 0.72)
            default:
                EmptyView()
        }
    }

    @ViewBuilder
    private func symbol(_ name: String, color: Color, backing: Double) -> some View {
        if isCompact {
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .fontWeight(.semibold)
                .foregroundStyle(color)
                .frame(width: 9, height: 9)
                .frame(width: diameter, height: diameter)
                .background(.black.opacity(backing), in: Circle())
        } else {
            Image(systemName: name)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
                .padding(4)
                .background(.black.opacity(backing), in: Circle())
        }
    }
}

// MARK: - Small Per-book Leaves

/// Favorite heart shown next to a title. Observes only `state.isFavorite`.
struct BookFavoriteHeart: View {
    let state: BookReadingState
    let font: Font

    var body: some View {
        if state.isFavorite {
            Image(systemName: "heart.fill")
                .font(font)
                .foregroundStyle(Color.accentColor)
        }
    }
}

/// Thin tile progress bar (`読了` label optional). Observes only this book's `BookReadingState`.
struct BookTileProgressBar: View {
    let state: BookReadingState
    var showsCompletedLabel: Bool = false

    @Environment(SettingsStore.self) private var settingsStore

    var body: some View {
        if state.progress > 0 && !state.isCompleted {
            ProgressView(value: state.progress)
                .tint(Color.accentColor)
                .scaleEffect(y: 0.7)
        } else if showsCompletedLabel && state.isCompleted {
            Text("読了")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ShioriPalette(appearance: settingsStore.shelfAppearance).secondaryText)
        } else {
            Color.clear.frame(height: 4)
        }
    }
}

/// Average progress of a series stack computed from the volumes' live reading states.
struct SeriesOverallProgressBar: View {
    let books: [MangaItem]

    @Environment(ReadingStateStore.self) private var readingStore

    var body: some View {
        let overall = books.isEmpty
            ? 0
            : books.reduce(0.0) { $0 + readingStore.state(for: $1).progress } / Double(books.count)
        if overall > 0 {
            ProgressView(value: overall)
                .tint(Color.accentColor)
                .scaleEffect(y: 0.7)
        } else {
            Color.clear.frame(height: 4)
        }
    }
}

extension View {
    /// Confirmation shown before reading progress is discarded. Attach outside any `.contextMenu`.
    func markAsUnreadConfirmation(isPresented: Binding<Bool>, onConfirm: @escaping () -> Void) -> some View {
        confirmationDialog("未読に戻しますか？", isPresented: isPresented, titleVisibility: .visible) {
            Button("未読に戻す", role: .destructive, action: onConfirm)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("読書の進捗が消去されます。")
        }
    }

    /// Confirmation shown before the downloaded copy of a Jellyfin book is deleted. Attach outside any `.contextMenu`.
    func deleteDownloadConfirmation(isPresented: Binding<Bool>, onConfirm: @escaping () -> Void) -> some View {
        confirmationDialog("ダウンロードファイルを削除しますか？", isPresented: isPresented, titleVisibility: .visible) {
            Button("ダウンロードファイルを削除", role: .destructive, action: onConfirm)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("しおりと読書の進捗は残ります。")
        }
    }

    /// Confirmation shown before a local book is deleted for good. Attach outside any `.contextMenu`.
    func removeFromLibraryConfirmation(isPresented: Binding<Bool>, onConfirm: @escaping () -> Void) -> some View {
        confirmationDialog("本棚から削除しますか？", isPresented: isPresented, titleVisibility: .visible) {
            Button("本棚から削除", role: .destructive, action: onConfirm)
                .accessibilityIdentifier("bookDetail.removeFromLibrary.confirm")
            Button("キャンセル", role: .cancel) {}
                .accessibilityIdentifier("bookDetail.removeFromLibrary.cancel")
        } message: {
            Text("書籍ファイル、しおり、読書履歴も削除されます。この操作は取り消せません。")
        }
    }

    /// Confirmation shown before the bookmark in `pending` is deleted. Attach outside any `.swipeActions`.
    func bookmarkRemovalConfirmation(
        _ pending: Binding<ShioriBookmark?>, onConfirm: @escaping (ShioriBookmark) -> Void,
    ) -> some View {
        let isPresented = Binding(
            get: { pending.wrappedValue != nil },
            set: {
                if !$0 {
                    pending.wrappedValue = nil
                }
            },
        )
        return confirmationDialog(
            "しおりを外しますか？", isPresented: isPresented, titleVisibility: .visible, presenting: pending.wrappedValue,
        ) { mark in
            Button("しおりを削除", role: .destructive) { onConfirm(mark) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("しおりのメモも削除されます。この操作は取り消せません。")
        }
    }

    /// Per-book context menu plus the confirmations it needs (a dialog inside `.contextMenu` never presents).
    func bookContextMenu(
        book: MangaItem,
        readingState: BookReadingState,
        downloadProgress: BookDownloadProgress,
        libraryStore: LibraryStore,
        allowsDelete: Bool = false,
        onShowDetail: @escaping () -> Void,
    ) -> some View {
        modifier(BookContextMenuModifier(
            book: book,
            readingState: readingState,
            downloadProgress: downloadProgress,
            libraryStore: libraryStore,
            allowsDelete: allowsDelete,
            onShowDetail: onShowDetail,
        ))
    }
}

private struct BookContextMenuModifier: ViewModifier {
    let book: MangaItem
    let readingState: BookReadingState
    let downloadProgress: BookDownloadProgress
    let libraryStore: LibraryStore
    let allowsDelete: Bool
    let onShowDetail: () -> Void

    @State private var confirmingMarkAsUnread = false
    @State private var confirmingDeleteDownload = false
    @State private var confirmingRemove = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                BookContextMenuItems(
                    book: book,
                    readingState: readingState,
                    downloadProgress: downloadProgress,
                    libraryStore: libraryStore,
                    allowsDelete: allowsDelete,
                    onShowDetail: onShowDetail,
                    onRequestMarkAsUnread: { confirmingMarkAsUnread = true },
                    onRequestDeleteDownload: { confirmingDeleteDownload = true },
                    onRequestRemove: { confirmingRemove = true },
                )
            }
            .markAsUnreadConfirmation(isPresented: $confirmingMarkAsUnread) {
                libraryStore.markAsUnread(bookId: book.id)
            }
            .deleteDownloadConfirmation(isPresented: $confirmingDeleteDownload) {
                libraryStore.deleteDownloadedFile(for: book)
            }
            .removeFromLibraryConfirmation(isPresented: $confirmingRemove) {
                libraryStore.removeLocalBook(book)
            }
    }
}

/// Shared per-book context menu items (詳細 / お気に入り / 未読に戻す / ダウンロード / 削除).
/// Reads favorite, reading & download state in its own body so the owning grid is never subscribed.
/// The store is passed in (not read from the environment) because menu content may be hosted outside the
/// view's environment.
struct BookContextMenuItems: View {
    let book: MangaItem
    let readingState: BookReadingState
    let downloadProgress: BookDownloadProgress
    let libraryStore: LibraryStore
    var allowsDelete: Bool = false
    let onShowDetail: () -> Void
    let onRequestMarkAsUnread: () -> Void
    let onRequestDeleteDownload: () -> Void
    let onRequestRemove: () -> Void

    var body: some View {
        Button { onShowDetail() } label: {
            Label("詳細", systemImage: "info.circle")
        }
        .accessibilityIdentifier("bookshelf.contextMenu.detail")
        Button { libraryStore.toggleFavorite(bookId: book.id) } label: {
            Label(
                readingState.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"),
                systemImage: readingState.isFavorite ? "heart.slash" : "heart",
            )
        }
        if !readingState.isUnread {
            Button(role: .destructive) { onRequestMarkAsUnread() } label: {
                Label("未読に戻す", systemImage: "arrow.counterclockwise")
            }
        }
        if book.source == .jellyfin && !downloadProgress.state.isDownloaded && !downloadProgress.isDownloading
            && (libraryStore.jellyfinClient.canDownloadBooks || !book.isSupportedFormat)
        {
            Button { libraryStore.downloadBook(libraryStore.live(book)) } label: {
                if book.isSupportedFormat {
                    Label("ダウンロード", systemImage: "arrow.down.circle")
                } else {
                    Label("非対応の形式", systemImage: "icloud.slash")
                }
            }
            .disabled(!book.isSupportedFormat)
        }
        if allowsDelete {
            if LibraryStore.canRemoveFromLibrary(book) {
                Button(role: .destructive) { onRequestRemove() } label: {
                    Label("本棚から削除", systemImage: "trash.fill")
                }
            } else if downloadProgress.state.isDownloaded {
                Button(role: .destructive) { onRequestDeleteDownload() } label: {
                    Label("ダウンロードファイルを削除", systemImage: "trash")
                }
            }
        }
    }
}
