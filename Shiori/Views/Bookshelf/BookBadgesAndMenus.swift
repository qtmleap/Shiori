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

    var body: some View {
        switch progress.state {
            case let .downloading(fraction):
                ZStack {
                    Circle().fill(.black.opacity(0.72))
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(3)
                }
                .frame(width: 22, height: 22)
            case .notDownloaded where showCloudBadge:
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(.black.opacity(0.62), in: Circle())
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow)
                    .padding(4)
                    .background(.black.opacity(0.72), in: Circle())
            default:
                EmptyView()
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

    var body: some View {
        if state.progress > 0 && !state.isCompleted {
            ProgressView(value: state.progress)
                .tint(Color.accentColor)
                .scaleEffect(y: 0.7)
        } else if showsCompletedLabel && state.isCompleted {
            Text("読了")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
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

/// Shared per-book context menu items (詳細 / お気に入り / ダウンロード / 削除).
/// Reads favorite & download state in its own body so the owning grid is never subscribed.
/// The store is passed in (not read from the environment) because menu content may be hosted outside the
/// view's environment.
struct BookContextMenuItems: View {
    let book: MangaItem
    let readingState: BookReadingState
    let downloadProgress: BookDownloadProgress
    let libraryStore: LibraryStore
    var allowsDelete: Bool = false
    let onShowDetail: () -> Void

    var body: some View {
        Button { onShowDetail() } label: {
            Label("詳細", systemImage: "info.circle")
        }
        Button { libraryStore.toggleFavorite(bookId: book.id) } label: {
            Label(
                readingState.isFavorite ? String(localized: "お気に入り解除") : String(localized: "お気に入り"),
                systemImage: readingState.isFavorite ? "heart.slash" : "heart",
            )
        }
        if book.source == .jellyfin && !downloadProgress.state.isDownloaded {
            Button { libraryStore.downloadBook(libraryStore.live(book)) } label: {
                Label("ダウンロード", systemImage: "arrow.down.circle")
            }
        }
        if allowsDelete {
            Button(role: .destructive) { libraryStore.deleteBook(book) } label: {
                Label("削除", systemImage: "trash")
            }
        }
    }
}
