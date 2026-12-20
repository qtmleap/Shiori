import Foundation

/// Catalog-only metadata parsed from one remote Jellyfin item. Applying it never touches reading progress
/// (`currentPage`, `totalPages`, `lastReadDate`) so it is safe to apply to the *live* item on the main actor
/// even if the user turned pages while the sync was in flight.
public struct RemoteBookPatch: Sendable, Hashable {
    public let bookId: String
    public let jellyfinItemId: String
    public let title: String
    public let seriesName: String
    public let volumeNumber: Double?
    public let author: String?
    public let primaryImageTag: String?
    public let isFavorite: Bool
    public let genres: [String]?
    public let publicationYear: Int?
    public let dateCreated: Date?
    public let remoteCompleted: Bool

    public func apply(to book: inout MangaItem) {
        book.title = title
        book.seriesName = seriesName
        book.volumeNumber = volumeNumber
        book.author = author
        if let primaryImageTag { book.primaryImageTag = primaryImageTag }
        book.isFavorite = isFavorite
        if let genres, !genres.isEmpty { book.genres = genres }
        if let publicationYear { book.publicationYear = publicationYear }
        if let dateCreated { book.dateAdded = dateCreated }
        if remoteCompleted { book.isCompleted = true }
    }
}

/// Result of a background Jellyfin sync merge. Only rows that actually differ are included.
public struct LibrarySyncPlan: Sendable {
    /// Patches for existing books whose metadata actually changed, with pre-computed derived keys.
    public var updates: [(patch: RemoteBookPatch, derived: BookDerived)]
    /// Brand-new books with pre-computed derived keys.
    public var insertions: [(book: MangaItem, derived: BookDerived)]
    public var remoteCount: Int
}

/// Pure, `nonisolated` parsing / sanitizing / merging helpers for library ingestion (Jellyfin sync, launch sanitize).
/// Safe to run on detached background tasks.
public enum LibrarySyncPlanner {
    /// Bump when `sanitizeBook` rules change to force a one-time re-sanitize pass on next launch.
    public static let catalogSchemaVersion = 2

    public static func isIgnoredFolderName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        let genericBuckets: Set = [
            "books", "book", "manga", "comics", "comic", "media",
            "data", "library", "calibre", "kindle", "ebooks", "ebook", "novels",
            "kfx", "epub", "cbz", "cbr", "pdf", "zip", "mobi", "azw3",
        ]
        if genericBuckets.contains(lower) || lower.hasPrefix("ku_") || lower.hasPrefix("_") {
            return true
        }
        if lower == "著者不明" || lower == "作者不明" || lower == "unknown" {
            return true
        }
        // Amazon ASIN folder names like "B08F1R4VWJ"
        if trimmed.count == 10, trimmed.hasPrefix("B0"),
           trimmed.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) })
        {
            return true
        }
        return false
    }

    public static func cleanMetadataValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isIgnoredFolderName(trimmed) ? nil : trimmed
    }

    public static func inferPathHints(from path: String?, title: String) -> (author: String?, series: String?) {
        guard let path, !path.isEmpty else { return (nil, nil) }
        let parts = path.split(separator: "/").map(String.init)
        // Drop filename and inspect directory segments, filtering generic buckets & ASIN folders
        let dirs = parts.dropLast().filter { !isIgnoredFolderName($0) }
        if dirs.count >= 2 {
            let authorCandidate = dirs[dirs.count - 2]
            let seriesCandidate = dirs[dirs.count - 1]
            let parsedAuthors = MangaItem.parseAuthors(from: authorCandidate, bookTitle: title)
            let validAuthor = parsedAuthors.isEmpty ? nil : parsedAuthors.joined(separator: ", ")
            return (author: validAuthor, series: seriesCandidate)
        } else if dirs.count == 1 {
            // A single parent directory may be either an author folder or a series/book folder;
            // reject it as author if it looks like the book's own title or a magazine/issue folder.
            let candidate = dirs[0]
            let parsedAuthors = MangaItem.parseAuthors(from: candidate, bookTitle: title)
            if !parsedAuthors.isEmpty {
                return (author: parsedAuthors.joined(separator: ", "), series: nil)
            }
            return (author: nil, series: candidate)
        }
        return (nil, nil)
    }

    /// Cleans polluted series / author metadata. Idempotent.
    public static func sanitizeBook(_ book: MangaItem) -> MangaItem {
        var copy = book
        if let folderName = copy.seriesName, isIgnoredFolderName(folderName) {
            copy.seriesName = MangaItem.inferSeriesName(from: copy.title)
        }
        let cleanedAuthors = MangaItem.parseAuthors(from: copy.author, bookTitle: copy.title)
        copy.author = cleanedAuthors.isEmpty ? nil : cleanedAuthors.joined(separator: ", ")
        return copy
    }

    public static func patch(for jfItem: JellyfinBaseItem) -> RemoteBookPatch {
        let pathHints = inferPathHints(from: jfItem.path, title: jfItem.name)
        let validJFSeries = cleanMetadataValue(jfItem.seriesName)
        let inferredSeries = validJFSeries ?? pathHints.series ?? MangaItem.inferSeriesName(from: jfItem.name)
        let inferredVolume = jfItem.indexNumber.map(Double.init) ?? MangaItem.inferVolumeNumber(from: jfItem.name)
        let rawAuthor = cleanMetadataValue(jfItem.primaryAuthor) ?? pathHints.author
        let parsedAuthors = MangaItem.parseAuthors(from: rawAuthor, bookTitle: jfItem.name)
        return RemoteBookPatch(
            bookId: "jf-\(jfItem.id)",
            jellyfinItemId: jfItem.id,
            title: jfItem.name,
            seriesName: inferredSeries,
            volumeNumber: inferredVolume,
            author: parsedAuthors.isEmpty ? nil : parsedAuthors.joined(separator: ", "),
            primaryImageTag: jfItem.primaryImageTag,
            isFavorite: jfItem.userData?.isFavorite ?? false,
            genres: jfItem.genres,
            publicationYear: jfItem.resolvedYear,
            dateCreated: jfItem.parsedDateCreated,
            remoteCompleted: jfItem.userData?.played ?? false,
        )
    }

    /// Merges a full remote listing against a snapshot of the current catalog. Runs entirely off the main actor.
    /// Unchanged rows are skipped so they are neither re-rendered nor re-persisted.
    public static func plan(existing: [MangaItem], remote: [JellyfinBaseItem], serverURL: String?) -> LibrarySyncPlan {
        var existingById: [String: Int] = [:]
        var existingByJFId: [String: Int] = [:]
        existingById.reserveCapacity(existing.count)
        for (i, book) in existing.enumerated() {
            existingById[book.id] = i
            if let jf = book.jellyfinItemId { existingByJFId[jf] = i }
        }

        var plan = LibrarySyncPlan(updates: [], insertions: [], remoteCount: remote.count)
        var insertedIds = Set<String>()
        for jfItem in remote {
            let patch = patch(for: jfItem)
            if let idx = existingById[patch.bookId] ?? existingByJFId[jfItem.id] {
                let before = existing[idx]
                var after = before
                patch.apply(to: &after)
                guard after != before else { continue }
                let livePatch = RemoteBookPatch(
                    bookId: before.id,
                    jellyfinItemId: patch.jellyfinItemId,
                    title: patch.title,
                    seriesName: patch.seriesName,
                    volumeNumber: patch.volumeNumber,
                    author: patch.author,
                    primaryImageTag: patch.primaryImageTag,
                    isFavorite: patch.isFavorite,
                    genres: patch.genres,
                    publicationYear: patch.publicationYear,
                    dateCreated: patch.dateCreated,
                    remoteCompleted: patch.remoteCompleted,
                )
                plan.updates.append((livePatch, BookDerived(book: after)))
            } else {
                guard insertedIds.insert(patch.bookId).inserted else { continue }
                let newBook = MangaItem(
                    id: patch.bookId,
                    title: jfItem.name,
                    seriesName: patch.seriesName,
                    volumeNumber: patch.volumeNumber,
                    author: patch.author,
                    overview: jfItem.overview,
                    source: .jellyfin,
                    jellyfinItemId: jfItem.id,
                    jellyfinParentId: jfItem.parentId,
                    primaryImageTag: jfItem.primaryImageTag,
                    serverURL: serverURL,
                    localFileName: nil,
                    fileExtension: jfItem.inferredExtension,
                    currentPage: 0,
                    totalPages: 0,
                    isCompleted: patch.remoteCompleted,
                    isFavorite: patch.isFavorite,
                    dateAdded: jfItem.parsedDateCreated ?? Date(),
                    tags: jfItem.tags ?? [],
                    genres: jfItem.genres ?? [],
                    publicationYear: jfItem.resolvedYear,
                )
                plan.insertions.append((newBook, BookDerived(book: newBook)))
            }
        }
        return plan
    }
}
