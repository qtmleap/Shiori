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
        bookId = book.id
        title = book.title
        imageTag = book.primaryImageTag
        jellyfinItemId = book.jellyfinItemId
        localFileName = book.localFileName
        fileExtension = book.fileExtension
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
            fileExtension: fileExtension,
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

    /// Carries the login in its headers, never in the URL.
    func remoteRequest(for cover: CoverDescriptor) -> URLRequest? {
        guard let itemId = cover.jellyfinItemId else { return nil }
        return jellyfinClient.coverImageURLRequest(itemId: itemId, tag: cover.imageTag)
    }
}

extension EnvironmentValues {
    @Entry var coverSourceResolver: CoverSourceResolver?
}

// MARK: - Per-book State Resolution

/// Resolves a book's live `BookReadingState` / `BookDownloadProgress` and hands them to `content`.
///
/// The lookups themselves are O(1) and not observed; only the leaf views that read properties of the returned
/// objects subscribe — to **this** book only. Use it to keep per-book observation out of list/grid parents.
struct BookStateReader<Content: View>: View {
    let book: MangaItem
    @ViewBuilder let content: (BookReadingState, BookDownloadProgress) -> Content

    @Environment(ReadingStateStore.self) private var readingStore
    @Environment(DownloadManager.self) private var downloadManager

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
    var readingState: BookReadingState?
    /// Source of the download badge (`nil` hides the badge).
    var downloadProgress: BookDownloadProgress?
    var aspectRatio: CGFloat = 0.70
    var showCloudBadge: Bool = true
    /// Set for covers up to about 60 pt wide.
    var usesCompactBadge: Bool = false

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
                    showCloudBadge: showCloudBadge && book.source == .jellyfin,
                    isSupported: book.isSupportedFormat,
                    isCompact: usesCompactBadge,
                )
                .padding(usesCompactBadge ? 3 : 5)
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
    @Environment(\.shioriAppearance) private var screenAppearance
    @Environment(SettingsStore.self) private var settingsStore: SettingsStore?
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
                    placeholderCover(width: geo.size.width)
                }

                // Subtle paper spine crease on the right (RTL Japanese book binding)
                HStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.18), .white.opacity(0.12), .black.opacity(0.12)],
                        startPoint: .leading,
                        endPoint: .trailing,
                    )
                    .frame(width: 7)
                }
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(.primary.opacity(0.12), lineWidth: 0.6),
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
                remoteRequest: resolver?.remoteRequest(for: cover),
            )
            guard !Task.isCancelled, let loaded else { return }
            image = loaded
            imageKey = key
        }
    }

    /// Narrower covers are list thumbnails with the title next to them.
    private static let minimumBadgeWidth: CGFloat = 64

    private func placeholderCover(width: CGFloat) -> some View {
        let palette = ShioriPalette(appearance: screenAppearance ?? settingsStore?.shelfAppearance ?? .system)
        let caption = PlaceholderCoverCaption(bookTitle: cover.title)
        return ZStack {
            LinearGradient(
                colors: [palette.placeholderTop, palette.placeholderBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing,
            )
            VStack(spacing: 6) {
                Image(systemName: "book.closed.fill")
                    .font(.title2)
                    .foregroundStyle(palette.primaryText.opacity(0.45))
                Text(caption.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 6)
                if let volume = caption.volume, width >= Self.minimumBadgeWidth {
                    Text("\(volume)巻")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.primaryText.opacity(0.12), in: Capsule())
                }
            }
        }
    }
}
