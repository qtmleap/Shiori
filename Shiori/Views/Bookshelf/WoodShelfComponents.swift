import ShioriCore
import SwiftUI

// MARK: - Cover Source Resolution (non-observed)

/// Value-only description of a book's cover. Contains just the fields that influence cover loading, so a
/// view holding it is not invalidated when unrelated fields (reading progress, shelves, …) of the item change.
struct CoverDescriptor: Equatable {
    let bookId: String
    let title: String
    let imageTag: String?
    let jellyfinItemId: String?
    let localFileName: String?
    let fileExtension: String

    init(book: MangaItem) {
        self.bookId = book.id
        self.title = book.title
        self.imageTag = book.primaryImageTag
        self.jellyfinItemId = book.jellyfinItemId
        self.localFileName = book.localFileName
        self.fileExtension = book.fileExtension
    }

    /// Memory/disk cache key (includes `primaryImageTag`, so changed server artwork busts the cache).
    var cacheKey: String {
        CoverImageCache.cacheKey(bookId: bookId, imageTag: imageTag)
    }

    /// `.task(id:)` key: reload when the artwork tag or the local file changes.
    var loadKey: String {
        cacheKey + "|" + (localFileName ?? "")
    }

    /// Minimal item for `DownloadManager.localURL(for:)` (which only inspects id / file name / extension).
    fileprivate var lookupItem: MangaItem {
        MangaItem(
            id: bookId,
            title: title,
            jellyfinItemId: jellyfinItemId,
            primaryImageTag: imageTag,
            localFileName: localFileName,
            fileExtension: fileExtension
        )
    }
}

/// Resolves where a cover can be loaded from (local EPUB / Jellyfin artwork).
///
/// It is created once in `ShioriApp` (identity-stable environment value) and is only consulted inside `.task`
/// closures, never during `body` evaluation, so cover views never subscribe to `DownloadManager` or
/// `JellyfinClient` changes.
@MainActor
final class CoverSourceResolver {
    private let downloadManager: DownloadManager
    private let jellyfinClient: JellyfinClient

    init(downloadManager: DownloadManager, jellyfinClient: JellyfinClient) {
        self.downloadManager = downloadManager
        self.jellyfinClient = jellyfinClient
    }

    func localFileURL(for cover: CoverDescriptor) -> URL? {
        downloadManager.localURL(for: cover.lookupItem)
    }

    func remoteURL(for cover: CoverDescriptor) -> URL? {
        guard let itemId = cover.jellyfinItemId else { return nil }
        return jellyfinClient.coverImageURL(itemId: itemId, tag: cover.imageTag)
    }
}

private struct CoverSourceResolverKey: EnvironmentKey {
    static let defaultValue: CoverSourceResolver? = nil
}

extension EnvironmentValues {
    var coverSourceResolver: CoverSourceResolver? {
        get { self[CoverSourceResolverKey.self] }
        set { self[CoverSourceResolverKey.self] = newValue }
    }
}

// MARK: - Per-book State Resolution

/// Resolves a book's live `BookReadingState` / `BookDownloadProgress` and hands them to `content`.
///
/// The lookups themselves are O(1) and not observed; only the leaf views that read properties of the returned
/// objects subscribe — to **this** book only. Use it to keep per-book observation out of list/grid parents.
struct BookStateReader<Content: View>: View {
    let book: MangaItem
    let content: (BookReadingState, BookDownloadProgress) -> Content

    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(DownloadManager.self) private var downloadManager

    init(book: MangaItem, @ViewBuilder content: @escaping (BookReadingState, BookDownloadProgress) -> Content) {
        self.book = book
        self.content = content
    }

    var body: some View {
        content(readingStore.state(for: book), downloadManager.progress(for: book))
    }
}

// MARK: - Book Cover

/// Renders a clean book cover asynchronously from local EPUB or Jellyfin server.
/// Badges (favorite heart, progress bar, volume count) live outside the cover so artwork and obi text are never obscured.
///
/// The cover holds no store references: artwork depends only on `CoverDescriptor` values, the bookmark ribbon
/// observes only `readingState.bookmarkColor`, and the download badge observes only `downloadProgress.state`.
struct BookCoverView: View {
    let book: MangaItem
    /// Source of the bookmark ribbon (`nil` hides the ribbon).
    var readingState: BookReadingState? = nil
    /// Source of the download badge (`nil` hides the badge).
    var downloadProgress: BookDownloadProgress? = nil
    var aspectRatio: CGFloat = 0.70
    var showCloudBadge: Bool = true

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BookCoverArtworkView(cover: CoverDescriptor(book: book), aspectRatio: aspectRatio)

            // Silk bookmark ribbon (しおり紐) hanging from top-right if bookmarked
            if let readingState {
                BookmarkRibbonBadge(state: readingState)
            }

            // Minimal download state indicator only when actively downloading or cloud-only
            if let downloadProgress {
                DownloadStateBadge(
                    progress: downloadProgress,
                    showCloudBadge: showCloudBadge && book.source == .jellyfin
                )
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
    }
}

/// Artwork + placeholder. Inputs are plain values, so SwiftUI skips this body unless the cover itself changes.
private struct BookCoverArtworkView: View {
    let cover: CoverDescriptor
    let aspectRatio: CGFloat

    @Environment(\.coverSourceResolver) private var resolver
    @State private var image: UIImage?
    @State private var imageKey: String?

    var body: some View {
        let cacheKey = cover.cacheKey
        let resolvedImage = (imageKey == cacheKey ? image : nil) ?? CoverImageCache.shared.cachedImage(forKey: cacheKey)
        GeometryReader { geo in
            ZStack {
                if let resolvedImage {
                    Image(uiImage: resolvedImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    placeholderCover
                }

                // Subtle paper spine crease on the right (RTL Japanese book binding)
                HStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.18), .white.opacity(0.12), .black.opacity(0.12)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 7)
                }
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(.primary.opacity(0.12), lineWidth: 0.6)
        )
        .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 3)
        .task(id: cover.loadKey) {
            let key = cover.cacheKey
            if let cached = CoverImageCache.shared.cachedImage(forKey: key) {
                if imageKey != key || image !== cached {
                    image = cached
                    imageKey = key
                }
                return
            }
            let loaded = await CoverImageCache.shared.loadCover(
                bookId: cover.bookId,
                imageTag: cover.imageTag,
                localFileURL: resolver?.localFileURL(for: cover),
                remoteURL: resolver?.remoteURL(for: cover)
            )
            guard !Task.isCancelled, let loaded else { return }
            image = loaded
            imageKey = key
        }
    }

    private var placeholderCover: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.22, green: 0.24, blue: 0.30),
                    Color(red: 0.13, green: 0.14, blue: 0.18)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 6) {
                Image(systemName: "book.closed.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.45))
                Text(MangaItem.stripPublisherSuffixes(from: cover.title))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 6)
            }
        }
    }
}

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
        case .downloading(let fraction):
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
                systemImage: readingState.isFavorite ? "heart.slash" : "heart"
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

/// Cover + single-line caption tile (Discover / Titles / Author works / See-all grids).
struct CaptionedBookTile: View {
    let book: MangaItem
    let caption: String
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var captionHeight: CGFloat? = nil
    var showsContextMenu: Bool = false
    var zoomSourcePrefix: String = "tile"
    let onTap: () -> Void
    var onShowDetail: () -> Void = {}

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.readerTransition) private var readerTransition

    var body: some View {
        let sourceID = "\(zoomSourcePrefix)-\(book.id)"
        BookStateReader(book: book) { reading, download in
            VStack(alignment: .leading, spacing: 6) {
                let cover = BookCoverView(
                    book: book,
                    readingState: reading,
                    downloadProgress: download,
                    showCloudBadge: showCloudBadge
                )
                .shioriReaderZoomSource(id: sourceID)
                .onTapGesture {
                    readerTransition?.markSource(sourceID)
                    onTap()
                }

                if showsContextMenu {
                    cover.contextMenu {
                        BookContextMenuItems(
                            book: book,
                            readingState: reading,
                            downloadProgress: download,
                            libraryStore: libraryStore,
                            onShowDetail: onShowDetail
                        )
                    }
                } else {
                    cover
                }

                if let captionHeight {
                    captionText.frame(height: captionHeight, alignment: .top)
                } else {
                    captionText
                }
            }
        }
    }

    private var captionText: some View {
        Text(caption)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .lineLimit(1)
    }
}

/// Stacked series cover + "name / n冊" caption (Discover / Titles / Author works / See-all grids).
struct SeriesStackCaptionTile: View {
    let group: MangaSeriesGroup
    let palette: ShioriPalette
    var showCloudBadge: Bool = true
    var captionHeight: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let rep = group.representativeBook {
                BookStateReader(book: rep) { reading, download in
                    StackedSeriesCardView(
                        group: group,
                        primaryReadingState: reading,
                        primaryDownloadProgress: download,
                        showCloudBadge: showCloudBadge
                    )
                }
            }
            if let captionHeight {
                caption.frame(height: captionHeight, alignment: .top)
            } else {
                caption
            }
        }
    }

    private var caption: some View {
        HStack(spacing: 4) {
            Text(group.name)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text("\(group.books.count)冊")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// Classic Japanese bookmark ribbon silhouette (しおり紐).
struct ShioriRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.45))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Stacked series cover card inspired by iBunkoHD's book stack (スタック表示).
/// Observes only the representative volume's `BookReadingState` / `BookDownloadProgress`.
struct StackedSeriesCardView: View {
    let group: MangaSeriesGroup
    let primaryReadingState: BookReadingState?
    let primaryDownloadProgress: BookDownloadProgress?
    var showCloudBadge: Bool = true

    var body: some View {
        ZStack {
            if group.books.count > 1 {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(white: 0.88))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.18), lineWidth: 0.7))
                    .aspectRatio(0.70, contentMode: .fit)
                    .offset(x: 5, y: -5)
                    .rotationEffect(.degrees(1.8))

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(white: 0.94))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.16), lineWidth: 0.7))
                    .aspectRatio(0.70, contentMode: .fit)
                    .offset(x: 2.5, y: -2.5)
                    .rotationEffect(.degrees(0.9))
            }

            if let rep = group.representativeBook {
                BookCoverView(
                    book: rep,
                    readingState: primaryReadingState,
                    downloadProgress: primaryDownloadProgress,
                    showCloudBadge: showCloudBadge
                )
            }
        }
    }
}

/// Procedural wood-grain bookshelf plank inspired by iBunkoHD / iBunkoS.
struct WoodShelfPlankView: View {
    let isDarkWood: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: isDarkWood
                    ? [Color(red: 0.37, green: 0.24, blue: 0.14), Color(red: 0.25, green: 0.15, blue: 0.08)]
                    : [Color(red: 0.86, green: 0.72, blue: 0.54), Color(red: 0.74, green: 0.58, blue: 0.39)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 9)
            .overlay(
                Rectangle()
                    .fill(.white.opacity(isDarkWood ? 0.10 : 0.26))
                    .frame(height: 1),
                alignment: .top
            )

            ZStack {
                LinearGradient(
                    colors: isDarkWood
                        ? [Color(red: 0.23, green: 0.14, blue: 0.08), Color(red: 0.16, green: 0.09, blue: 0.05)]
                        : [Color(red: 0.72, green: 0.55, blue: 0.36), Color(red: 0.62, green: 0.45, blue: 0.28)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(spacing: 3) {
                    Rectangle().fill(.black.opacity(0.08)).frame(height: 1)
                    Rectangle().fill(.white.opacity(0.05)).frame(height: 1)
                    Rectangle().fill(.black.opacity(0.10)).frame(height: 1)
                }
            }
            .frame(height: 13)

            LinearGradient(
                colors: [.black.opacity(isDarkWood ? 0.40 : 0.18), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 10)
        }
    }
}

struct WoodShelfBackdrop: View {
    let appearance: ShelfAppearance

    var body: some View {
        ShioriPalette(appearance: appearance).backgroundGradient
            .ignoresSafeArea()
    }
}
