import Foundation

/// Pure, `nonisolated` parsing / sanitizing / merging helpers for library ingestion (Jellyfin sync, launch sanitize).
/// Safe to run on detached background tasks.
public enum LibrarySyncPlanner {
    /// Bump when `sanitizeBook` rules change to force a one-time re-sanitize pass on next launch.
    public static let catalogSchemaVersion = 2

    public static func isIgnoredFolderName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return true
        }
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
}
