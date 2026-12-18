import ShioriCore
import SwiftUI

/// Renders a clean book cover asynchronously from local EPUB or Jellyfin server.
/// Badges (favorite heart, progress bar, volume count) live outside the cover so artwork and obi text are never obscured.
struct BookCoverView: View {
    let book: MangaItem
    let bookmarkColor: BookmarkRibbonColor?
    let downloadState: DownloadState
    var aspectRatio: CGFloat = 0.70
    var showCloudBadge: Bool = true

    @EnvironmentObject private var jellyfinClient: JellyfinClient
    @EnvironmentObject private var downloadManager: DownloadManager
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            let resolvedImage = image ?? CoverImageCache.shared.cachedImage(forKey: book.id)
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

            // Silk bookmark ribbon (しおり紐) hanging from top-right if bookmarked
            if let ribbon = bookmarkColor {
                ShioriRibbonShape()
                    .fill(ribbon.color)
                    .frame(width: 14, height: 24)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, x: 0, y: 1.5)
                    .padding(.trailing, 7)
                    .offset(y: -1)
            }

            // Minimal download state indicator only when actively downloading or cloud-only
            downloadBadge
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .task(id: book.id + (book.localFileName ?? "")) {
            if let cached = CoverImageCache.shared.cachedImage(forKey: book.id) {
                self.image = cached
                return
            }
            let localURL = downloadManager.localURL(for: book)
            self.image = await CoverImageCache.shared.loadCover(
                for: book,
                jellyfinClient: jellyfinClient,
                localFileURL: localURL
            )
        }
    }

    @ViewBuilder
    private var downloadBadge: some View {
        switch downloadState {
        case .downloading(let progress):
            ZStack {
                Circle().fill(.black.opacity(0.72))
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(3)
            }
            .frame(width: 22, height: 22)
        case .notDownloaded where showCloudBadge && book.source == .jellyfin:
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
                Text(book.displayTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 6)
            }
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
struct StackedSeriesCardView: View {
    let group: MangaSeriesGroup
    let primaryBookmarkColor: BookmarkRibbonColor?
    let primaryDownloadState: DownloadState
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
                    bookmarkColor: primaryBookmarkColor,
                    downloadState: primaryDownloadState,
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
