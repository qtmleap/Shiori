import ShioriCore
import SwiftUI

struct BookmarkPageThumbView: View {
    let book: MangaItem?
    let pageIndex: Int

    @Environment(\.coverSourceResolver) private var coverSources
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "doc.text")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(.primary.opacity(0.14), lineWidth: 0.6),
        )
        .task(id: "\(book?.id ?? "")-\(pageIndex)-\(book?.localFileName ?? "")") {
            guard let book else { return }
            let cover = CoverDescriptor(book: book)
            if let localURL = coverSources?.localFileURL(for: cover) {
                // Disk cache hit → no EPUB parsing at all; miss → cached open + async thumbnail decode, then persist.
                let pageThumb = await BookmarkThumbnailCache.thumbnail(
                    bookId: book.id,
                    pageIndex: pageIndex,
                    epubURL: localURL,
                )
                guard !Task.isCancelled else { return }
                if let pageThumb {
                    image = pageThumb
                    return
                }
            }
            let coverImage = await CoverImageCache.shared.loadCover(
                bookId: cover.bookId,
                imageTag: cover.imageTag,
                localFileURL: coverSources?.localFileURL(for: cover),
                remoteRequest: coverSources?.remoteRequest(for: cover),
            )
            guard !Task.isCancelled, let coverImage else { return }
            image = coverImage
        }
    }
}

/// Persistent page-thumbnail cache for bookmark rows (`Caches/ShioriBookmarkThumbs/`).
///
/// All work runs off the main actor inside the caller's structured task, so a row scrolled off-screen
/// (cancelled `.task`) stops decoding immediately.
enum BookmarkThumbnailCache {
    static let maxDimension: CGFloat = 180

    private static let directory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("ShioriBookmarkThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func fileURL(bookId: String, pageIndex: Int) -> URL? {
        let safeId = String(bookId.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" ? Character(scalar) : "_"
        })
        return directory?.appendingPathComponent("\(safeId)-p\(pageIndex)-\(Int(maxDimension)).jpg")
    }

    /// Disk hit → decoded thumbnail; miss → `EPUBParser.openCached` + `loadThumbnail`, persisted as JPEG.
    nonisolated static func thumbnail(bookId: String, pageIndex: Int, epubURL: URL) async -> UIImage? {
        let cacheURL = fileURL(bookId: bookId, pageIndex: pageIndex)
        if let cacheURL,
           let data = try? Data(contentsOf: cacheURL),
           let cached = UIImage(data: data)
        {
            return cached.preparingForDisplay() ?? cached
        }
        if Task.isCancelled {
            return nil
        }
        // Serialized per process so several cold rows of the same book parse the EPUB once
        // (later callers hit `EPUBParser`'s document cache).
        guard let doc = await DocumentOpener.shared.open(epubURL) else { return nil }
        if Task.isCancelled {
            return nil
        }
        guard let thumb = await doc.loadThumbnail(at: pageIndex, maxDimension: maxDimension) else { return nil }
        if let cacheURL, let data = thumb.jpegData(compressionQuality: 0.82) {
            try? data.write(to: cacheURL, options: .atomic)
        }
        return thumb
    }

    /// Removes every persisted bookmark thumbnail (Settings → キャッシュ削除).
    static func clearAll() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private actor DocumentOpener {
        static let shared = DocumentOpener()

        func open(_ url: URL) -> EPUBDocument? {
            guard !Task.isCancelled, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try? EPUBParser.openCached(url: url)
        }
    }
}
