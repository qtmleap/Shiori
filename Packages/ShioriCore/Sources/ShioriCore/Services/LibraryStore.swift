import Foundation
import UIKit

public enum ShelfFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case reading
    case completed
    case favorites
    case downloaded

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return ShioriL10n.text("すべて")
        case .unread: return ShioriL10n.text("未読")
        case .reading: return ShioriL10n.text("読書中")
        case .completed: return ShioriL10n.text("読了")
        case .favorites: return ShioriL10n.text("お気に入り")
        case .downloaded: return ShioriL10n.text("DL済")
        }
    }
}

public enum ShelfGrouping: String, CaseIterable, Identifiable, Sendable {
    case series
    case author
    case genre
    case year
    case none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .series: return ShioriL10n.text("シリーズ別")
        case .author: return ShioriL10n.text("作者別")
        case .genre: return ShioriL10n.text("ジャンル別")
        case .year: return ShioriL10n.text("発行年別")
        case .none: return ShioriL10n.text("まとめなし")
        }
    }

    public var icon: String {
        switch self {
        case .series: return "square.stack.3d.up"
        case .author: return "person.2"
        case .genre: return "tag"
        case .year: return "calendar"
        case .none: return "rectangle.grid.3x2"
        }
    }
}

public enum ShelfSortOrder: String, CaseIterable, Identifiable, Sendable {
    case recentlyRead
    case titleAscending
    case titleDescending
    case authorAscending
    case yearNewest
    case yearOldest
    case dateAddedNewest

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .recentlyRead: return ShioriL10n.text("最近読んだ順")
        case .titleAscending: return ShioriL10n.text("タイトル (昇順)")
        case .titleDescending: return ShioriL10n.text("タイトル (降順)")
        case .authorAscending: return ShioriL10n.text("作者順")
        case .yearNewest: return ShioriL10n.text("発行年 (新しい順)")
        case .yearOldest: return ShioriL10n.text("発行年 (古い順)")
        case .dateAddedNewest: return ShioriL10n.text("追加順")
        }
    }
}

private struct PersistedShioriState: Codable {
    var books: [MangaItem]
    var bookmarks: [ShioriBookmark]
    var history: [ReadingHistoryEntry]
    var shelves: [CustomShelf]
    var settings: ReaderSettings
    var didSeedSamples: Bool
}

@MainActor
public final class LibraryStore: ObservableObject {
    @Published public var books: [MangaItem] = []
    @Published public var bookmarks: [ShioriBookmark] = []
    @Published public var history: [ReadingHistoryEntry] = []
    @Published public var shelves: [CustomShelf] = CustomShelf.defaultShelves
    @Published public var settings: ReaderSettings = ReaderSettings()
    @Published public var isSyncingJellyfin: Bool = false
    @Published public var lastSyncMessage: String?
    @Published public var lastSyncFailed: Bool = false

    private var didSeedSamples = false
    private let legacyStateURL: URL
    private let settingsKey = "shiori.readerSettings.v1"
    private let seededKey = "shiori.didSeedSamples.v1"
    public let dataStore: ShioriSwiftDataStore?
    public let downloadManager: DownloadManager
    public let jellyfinClient: JellyfinClient

    public init(jellyfinClient: JellyfinClient, downloadManager: DownloadManager, inMemoryStore: Bool = false) {
        self.jellyfinClient = jellyfinClient
        self.downloadManager = downloadManager
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.legacyStateURL = docs.appendingPathComponent("shiori_library_state.json")
        self.dataStore = try? ShioriSwiftDataStore(inMemory: inMemoryStore)
        loadState()
        pruneSampleBooksIfRealLibraryExists()
    }

    /// Removes bundled sample books (and their bookmarks/history) once real Jellyfin or local books exist.
    public func pruneSampleBooksIfRealLibraryExists() {
        let hasReal = books.contains { $0.source != .sample }
        guard hasReal else { return }
        let sampleIds = Set(books.filter { $0.source == .sample }.map(\.id))
        guard !sampleIds.isEmpty else { return }
        for book in books where sampleIds.contains(book.id) {
            downloadManager.deleteDownloadedFile(for: book)
            dataStore?.deleteBook(id: book.id)
            dataStore?.deleteBookmarks(forBookId: book.id)
        }
        books.removeAll { sampleIds.contains($0.id) }
        bookmarks.removeAll { sampleIds.contains($0.bookId) }
        history.removeAll { sampleIds.contains($0.bookId) }
        dataStore?.replaceHistory(history)
    }

    private func sanitizeBook(_ book: MangaItem) -> MangaItem {
        var copy = book
        if let s = copy.seriesName, Self.isIgnoredFolderName(s) {
            copy.seriesName = MangaItem.inferSeriesName(from: copy.title)
        }
        let cleanedAuthors = MangaItem.parseAuthors(from: copy.author, bookTitle: copy.title)
        copy.author = cleanedAuthors.isEmpty ? nil : cleanedAuthors.joined(separator: ", ")
        return copy
    }

    private func loadState() {
        // 1. Load lightweight ReaderSettings from UserDefaults
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: data) {
            self.settings = decoded
        }
        self.didSeedSamples = UserDefaults.standard.bool(forKey: seededKey)

        // 2. Load books, bookmarks, history, shelves directly from SwiftData
        if let dataStore {
            let storedBooks = dataStore.fetchAllBooks()
            if !storedBooks.isEmpty {
                self.books = storedBooks.map(sanitizeBook)
                self.bookmarks = dataStore.fetchAllBookmarks()
                self.history = dataStore.fetchAllHistory()
                let storedShelves = dataStore.fetchAllShelves()
                self.shelves = storedShelves.isEmpty ? CustomShelf.defaultShelves : storedShelves
                return
            }
        }

        // 3. One-time seamless migration from legacy JSON file -> SwiftData
        guard let data = try? Data(contentsOf: legacyStateURL),
              let state = try? JSONDecoder().decode(PersistedShioriState.self, from: data) else {
            return
        }
        let cleanedBooks = state.books.map(sanitizeBook)
        let cleanedShelves = state.shelves.filter { $0.id != "shelf-reading" && $0.id != "shelf-favorites" }
        self.books = cleanedBooks
        self.bookmarks = state.bookmarks
        self.history = state.history
        self.shelves = cleanedShelves.isEmpty ? CustomShelf.defaultShelves : cleanedShelves
        self.settings = state.settings
        self.didSeedSamples = state.didSeedSamples

        // Persist migrated data into SwiftData + UserDefaults
        saveSettings()
        if let dataStore {
            dataStore.upsertBooksBatch(cleanedBooks)
            for mark in state.bookmarks { dataStore.upsertBookmark(mark) }
            dataStore.replaceHistory(state.history)
            dataStore.replaceShelves(self.shelves)
        }
    }

    public func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
        UserDefaults.standard.set(didSeedSamples, forKey: seededKey)
    }

    public func saveState() {
        saveSettings()
        if let dataStore {
            dataStore.upsertBooksBatch(books)
            dataStore.replaceShelves(shelves)
        }
    }

    public func cachedJellyfinFolder(parentId: String) -> [JellyfinBaseItem] {
        guard let serverId = jellyfinClient.session?.serverId, let dataStore else { return [] }
        return dataStore.fetchCachedJellyfinFolder(serverId: serverId, parentId: parentId)
    }

    public func cacheJellyfinFolder(parentId: String, items: [JellyfinBaseItem]) {
        guard let serverId = jellyfinClient.session?.serverId, let dataStore else { return }
        dataStore.saveJellyfinFolder(serverId: serverId, parentId: parentId, items: items)
    }

    public func seedSampleEPUBs() {
        for spec in SampleEPUBGenerator.defaultSamples {
            let dest = downloadManager.booksDirectory.appendingPathComponent(spec.fileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? SampleEPUBGenerator.generateEPUB(spec: spec, at: dest)
            }
            if !books.contains(where: { $0.localFileName == spec.fileName }) {
                let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                let item = MangaItem(
                    id: "sample-\(spec.fileName)",
                    title: spec.title,
                    seriesName: spec.seriesName,
                    volumeNumber: spec.volumeNumber,
                    author: spec.author,
                    overview: nil,
                    source: .sample,
                    localFileName: spec.fileName,
                    fileExtension: "epub",
                    fileSizeBytes: size,
                    currentPage: 0,
                    totalPages: spec.pageCount,
                    isCompleted: false,
                    isFavorite: spec.volumeNumber == 1,
                    preferredDirection: .rtl,
                    shelfIds: spec.volumeNumber == 1 ? [] : ["shelf-tsundoku"],
                    tags: ["サンプル", "EPUB 3.0", "右開き"]
                )
                books.append(item)
            }
        }
        didSeedSamples = true
        saveState()
    }

    public func importLocalEPUB(from securityScopedURL: URL) throws -> MangaItem {
        let didAccess = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { securityScopedURL.stopAccessingSecurityScopedResource() }
        }

        let ext = securityScopedURL.pathExtension.lowercased().isEmpty ? "epub" : securityScopedURL.pathExtension.lowercased()
        let bookId = UUID().uuidString
        let destFileName = "\(bookId).\(ext)"
        let destURL = downloadManager.booksDirectory.appendingPathComponent(destFileName)

        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: securityScopedURL, to: destURL)

        let doc = try EPUBParser.open(url: destURL)
        let rawTitle = doc.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false) ? rawTitle! : securityScopedURL.deletingPathExtension().lastPathComponent
        let size = (try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)

        if let cover = doc.coverImage() {
            CoverImageCache.shared.store(cover, forKey: bookId)
        }

        let item = MangaItem(
            id: bookId,
            title: title,
            seriesName: MangaItem.inferSeriesName(from: title),
            volumeNumber: MangaItem.inferVolumeNumber(from: title),
            author: doc.metadata.author,
            source: .local,
            localFileName: destFileName,
            fileExtension: ext,
            fileSizeBytes: size,
            currentPage: 0,
            totalPages: doc.pageCount,
            preferredDirection: doc.metadata.pageProgressionDirection
        )
        books.insert(item, at: 0)
        dataStore?.upsertBook(item)
        return item
    }

    @discardableResult
    public func upsertJellyfinBook(_ jfItem: JellyfinBaseItem, folderSeriesName: String? = nil, saveImmediately: Bool = true) -> MangaItem {
        let bookId = "jf-\(jfItem.id)"
        let pathHints = Self.inferPathHints(from: jfItem.path, title: jfItem.name)
        let validJFSeries = Self.cleanMetadataValue(jfItem.seriesName)
        let validFolderSeries = Self.cleanMetadataValue(folderSeriesName)
        let inferredSeries = validJFSeries ?? validFolderSeries ?? pathHints.series ?? MangaItem.inferSeriesName(from: jfItem.name)
        let inferredVolume = jfItem.indexNumber.map(Double.init) ?? MangaItem.inferVolumeNumber(from: jfItem.name)
        let rawAuthor = Self.cleanMetadataValue(jfItem.primaryAuthor) ?? pathHints.author
        let parsedAuthors = MangaItem.parseAuthors(from: rawAuthor, bookTitle: jfItem.name)
        let inferredAuthor = parsedAuthors.isEmpty ? nil : parsedAuthors.joined(separator: ", ")
        let remoteProgress = JellyfinClient.progressRatio(from: jfItem.userData)
        let remoteCompleted = jfItem.userData?.played ?? false
        let remoteFavorite = jfItem.userData?.isFavorite ?? false

        if let idx = books.firstIndex(where: { $0.id == bookId || $0.jellyfinItemId == jfItem.id }) {
            books[idx].title = jfItem.name
            books[idx].seriesName = inferredSeries
            books[idx].volumeNumber = inferredVolume
            books[idx].author = inferredAuthor ?? books[idx].author
            books[idx].overview = jfItem.overview ?? books[idx].overview
            books[idx].primaryImageTag = jfItem.primaryImageTag ?? books[idx].primaryImageTag
            books[idx].isFavorite = remoteFavorite
            if let genres = jfItem.genres, !genres.isEmpty { books[idx].genres = genres }
            if let year = jfItem.resolvedYear { books[idx].publicationYear = year }
            if let created = jfItem.parsedDateCreated { books[idx].dateAdded = created }
            if remoteCompleted && !books[idx].isCompleted {
                books[idx].isCompleted = true
            } else if books[idx].totalPages > 0 && remoteProgress > 0 && books[idx].currentPage == 0 {
                books[idx].currentPage = min(books[idx].totalPages - 1, Int(remoteProgress * Double(books[idx].totalPages)))
            }
            if saveImmediately { dataStore?.upsertBook(books[idx]) }
            return books[idx]
        } else {
            let newBook = MangaItem(
                id: bookId,
                title: jfItem.name,
                seriesName: inferredSeries,
                volumeNumber: inferredVolume,
                author: inferredAuthor,
                overview: jfItem.overview,
                source: .jellyfin,
                jellyfinItemId: jfItem.id,
                jellyfinParentId: jfItem.parentId,
                primaryImageTag: jfItem.primaryImageTag,
                serverURL: jellyfinClient.session?.serverURL,
                localFileName: nil,
                fileExtension: jfItem.inferredExtension,
                currentPage: 0,
                totalPages: 0,
                isCompleted: remoteCompleted,
                isFavorite: remoteFavorite,
                dateAdded: jfItem.parsedDateCreated ?? Date(),
                tags: jfItem.tags ?? [],
                genres: jfItem.genres ?? [],
                publicationYear: jfItem.resolvedYear
            )
            books.append(newBook)
            if saveImmediately { dataStore?.upsertBook(newBook) }
            return newBook
        }
    }

    private static func isIgnoredFolderName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        let genericBuckets: Set<String> = [
            "books", "book", "manga", "comics", "comic", "media",
            "data", "library", "calibre", "kindle", "ebooks", "ebook", "novels",
            "kfx", "epub", "cbz", "cbr", "pdf", "zip", "mobi", "azw3"
        ]
        if genericBuckets.contains(lower) || lower.hasPrefix("ku_") || lower.hasPrefix("_") {
            return true
        }
        if lower == "著者不明" || lower == "作者不明" || lower == "unknown" {
            return true
        }
        // Amazon ASIN folder names like "B08F1R4VWJ"
        if trimmed.count == 10, trimmed.hasPrefix("B0"),
           trimmed.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            return true
        }
        return false
    }

    private static func cleanMetadataValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isIgnoredFolderName(trimmed) ? nil : trimmed
    }

    private static func inferPathHints(from path: String?, title: String) -> (author: String?, series: String?) {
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

    public func syncBooksFromJellyfin() async {
        guard jellyfinClient.isConnected else { return }
        isSyncingJellyfin = true
        defer { isSyncingJellyfin = false }

        do {
            let remoteItems = try await jellyfinClient.fetchItems(recursive: true, onlyBooks: true)
            // Build O(1) index map for fast batch upsert across 1,000+ books
            var existingById: [String: Int] = [:]
            var existingByJFId: [String: Int] = [:]
            for (i, book) in books.enumerated() {
                existingById[book.id] = i
                if let jf = book.jellyfinItemId { existingByJFId[jf] = i }
            }

            var updatedBooks = books
            for jfItem in remoteItems {
                let bookId = "jf-\(jfItem.id)"
                let pathHints = Self.inferPathHints(from: jfItem.path, title: jfItem.name)
                let validJFSeries = Self.cleanMetadataValue(jfItem.seriesName)
                let inferredSeries = validJFSeries ?? pathHints.series ?? MangaItem.inferSeriesName(from: jfItem.name)
                let inferredVolume = jfItem.indexNumber.map(Double.init) ?? MangaItem.inferVolumeNumber(from: jfItem.name)
                let rawAuthor = Self.cleanMetadataValue(jfItem.primaryAuthor) ?? pathHints.author
                let parsedAuthors = MangaItem.parseAuthors(from: rawAuthor, bookTitle: jfItem.name)
                let inferredAuthor = parsedAuthors.isEmpty ? nil : parsedAuthors.joined(separator: ", ")
                let remoteCompleted = jfItem.userData?.played ?? false
                let remoteFavorite = jfItem.userData?.isFavorite ?? false

                if let idx = existingById[bookId] ?? existingByJFId[jfItem.id] {
                    updatedBooks[idx].title = jfItem.name
                    updatedBooks[idx].seriesName = inferredSeries
                    updatedBooks[idx].volumeNumber = inferredVolume
                    updatedBooks[idx].author = inferredAuthor
                    updatedBooks[idx].primaryImageTag = jfItem.primaryImageTag ?? updatedBooks[idx].primaryImageTag
                    updatedBooks[idx].isFavorite = remoteFavorite
                    if let genres = jfItem.genres, !genres.isEmpty { updatedBooks[idx].genres = genres }
                    if let year = jfItem.resolvedYear { updatedBooks[idx].publicationYear = year }
                    if let created = jfItem.parsedDateCreated { updatedBooks[idx].dateAdded = created }
                    if remoteCompleted { updatedBooks[idx].isCompleted = true }
                } else {
                    let newBook = MangaItem(
                        id: bookId,
                        title: jfItem.name,
                        seriesName: inferredSeries,
                        volumeNumber: inferredVolume,
                        author: inferredAuthor,
                        overview: jfItem.overview,
                        source: .jellyfin,
                        jellyfinItemId: jfItem.id,
                        jellyfinParentId: jfItem.parentId,
                        primaryImageTag: jfItem.primaryImageTag,
                        serverURL: jellyfinClient.session?.serverURL,
                        localFileName: nil,
                        fileExtension: jfItem.inferredExtension,
                        currentPage: 0,
                        totalPages: 0,
                        isCompleted: remoteCompleted,
                        isFavorite: remoteFavorite,
                        dateAdded: jfItem.parsedDateCreated ?? Date(),
                        tags: jfItem.tags ?? [],
                        genres: jfItem.genres ?? [],
                        publicationYear: jfItem.resolvedYear
                    )
                    existingById[bookId] = updatedBooks.count
                    existingByJFId[jfItem.id] = updatedBooks.count
                    updatedBooks.append(newBook)
                }
            }
            self.books = updatedBooks
            pruneSampleBooksIfRealLibraryExists()
            dataStore?.upsertBooksBatch(self.books)
            lastSyncFailed = false
            lastSyncMessage = ShioriL10n.text("\(remoteItems.count) 冊を同期しました")
        } catch {
            lastSyncFailed = true
            lastSyncMessage = ShioriL10n.text("同期エラー: \(error.localizedDescription)")
        }
    }

    public func downloadBook(_ item: MangaItem) {
        downloadManager.startDownload(item: item, jellyfinClient: jellyfinClient) { [weak self] result in
            guard let self else { return }
            if case .success(let localURL) = result {
                Task { @MainActor in
                    self.finalizeDownloadedBook(bookId: item.id, localURL: localURL)
                }
            }
        }
    }

    private func finalizeDownloadedBook(bookId: String, localURL: URL) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].localFileName = localURL.lastPathComponent
        if let size = try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            books[idx].fileSizeBytes = Int64(size)
        }
        Task.detached(priority: .utility) {
            guard let doc = try? EPUBParser.open(url: localURL) else { return }
            let count = doc.pageCount
            let dir = doc.metadata.pageProgressionDirection
            let cover = doc.coverImage()
            await MainActor.run {
                if let cover {
                    CoverImageCache.shared.store(cover, forKey: bookId)
                }
                if let currentIdx = self.books.firstIndex(where: { $0.id == bookId }) {
                    self.books[currentIdx].totalPages = count
                    if self.books[currentIdx].preferredDirection == nil {
                        self.books[currentIdx].preferredDirection = dir
                    }
                    self.dataStore?.upsertBook(self.books[currentIdx])
                }
            }
        }
        dataStore?.upsertBook(books[idx])
    }

    public func updateReadingProgress(
        bookId: String,
        currentPage: Int,
        totalPages: Int,
        recordHistory: Bool = true
    ) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let clampedPage = max(0, min(currentPage, max(0, totalPages - 1)))
        let completed = totalPages > 0 && clampedPage >= totalPages - 1

        books[idx].currentPage = clampedPage
        if totalPages > 0 {
            books[idx].totalPages = totalPages
        }
        books[idx].isCompleted = completed
        books[idx].lastReadDate = Date()

        let bookTitle = books[idx].title
        let jfId = books[idx].jellyfinItemId

        if recordHistory {
            history.removeAll { $0.bookId == bookId }
            history.insert(
                ReadingHistoryEntry(
                    bookId: bookId,
                    bookTitle: bookTitle,
                    pageIndex: clampedPage,
                    totalPages: totalPages,
                    readAt: Date()
                ),
                at: 0
            )
            if history.count > 100 {
                history = Array(history.prefix(100))
            }
        }

        dataStore?.upsertBook(books[idx])
        if recordHistory {
            dataStore?.replaceHistory(history)
        }

        if let jfId, jellyfinClient.isConnected {
            Task {
                await jellyfinClient.syncReadingProgress(
                    itemId: jfId,
                    currentPage: clampedPage,
                    totalPages: totalPages,
                    isCompleted: completed
                )
            }
        }
    }

    public func updatePerBookReaderOptions(
        bookId: String,
        direction: ReadingDirection?,
        singleCover: Bool?,
        spreadShift: Bool?
    ) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].preferredDirection = direction
        books[idx].singleCoverOverride = singleCover
        books[idx].spreadShiftOverride = spreadShift
        dataStore?.upsertBook(books[idx])
    }

    public func toggleFavorite(bookId: String) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].isFavorite.toggle()
        let newFavorite = books[idx].isFavorite
        let jfId = books[idx].jellyfinItemId
        dataStore?.upsertBook(books[idx])

        if let jfId, jellyfinClient.isConnected {
            Task {
                await jellyfinClient.syncFavorite(itemId: jfId, isFavorite: newFavorite)
            }
        }
    }

    public func deleteBook(_ item: MangaItem) {
        downloadManager.deleteDownloadedFile(for: item)
        books.removeAll { $0.id == item.id }
        bookmarks.removeAll { $0.bookId == item.id }
        history.removeAll { $0.bookId == item.id }
        dataStore?.deleteBook(id: item.id)
        dataStore?.deleteBookmarks(forBookId: item.id)
        dataStore?.replaceHistory(history)
    }

    public func bookmarks(for bookId: String) -> [ShioriBookmark] {
        bookmarks
            .filter { $0.bookId == bookId }
            .sorted { $0.pageIndex < $1.pageIndex }
    }

    public func bookmark(for bookId: String, pageIndex: Int) -> ShioriBookmark? {
        bookmarks.first { $0.bookId == bookId && $0.pageIndex == pageIndex }
    }

    public func upsertBookmark(
        book: MangaItem,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String?,
        note: String,
        ribbonColor: BookmarkRibbonColor
    ) {
        if let idx = bookmarks.firstIndex(where: { $0.bookId == book.id && $0.pageIndex == pageIndex }) {
            bookmarks[idx].note = note
            bookmarks[idx].ribbonColor = ribbonColor
            bookmarks[idx].chapterTitle = chapterTitle
            bookmarks[idx].updatedAt = Date()
            dataStore?.upsertBookmark(bookmarks[idx])
        } else {
            let created = ShioriBookmark(
                bookId: book.id,
                bookTitle: book.title,
                pageIndex: pageIndex,
                totalPages: totalPages,
                chapterTitle: chapterTitle,
                note: note,
                ribbonColor: ribbonColor
            )
            bookmarks.insert(created, at: 0)
            dataStore?.upsertBookmark(created)
        }
    }

    public func removeBookmark(id: String) {
        bookmarks.removeAll { $0.id == id }
        dataStore?.deleteBookmark(id: id)
    }

    public func addShelf(name: String, iconName: String = "books.vertical.fill", appearanceOverride: ShelfAppearance? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        shelves.append(CustomShelf(name: trimmed, iconName: iconName, appearanceOverride: appearanceOverride))
        dataStore?.replaceShelves(shelves)
    }

    public func deleteShelf(id: String) {
        shelves.removeAll { $0.id == id }
        for idx in books.indices {
            books[idx].shelfIds.removeAll { $0 == id }
        }
        dataStore?.replaceShelves(shelves)
        dataStore?.upsertBooksBatch(books)
    }

    public func toggleBook(_ bookId: String, inShelf shelfId: String) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        if books[idx].shelfIds.contains(shelfId) {
            books[idx].shelfIds.removeAll { $0 == shelfId }
        } else {
            books[idx].shelfIds.append(shelfId)
        }
        dataStore?.upsertBook(books[idx])
    }

    public var continueReadingBooks: [MangaItem] {
        books
            .filter { $0.lastReadDate != nil && !$0.isCompleted }
            .sorted { ($0.lastReadDate ?? .distantPast) > ($1.lastReadDate ?? .distantPast) }
    }

    public func filteredBooks(
        shelfId: String?,
        filter: ShelfFilter,
        searchText: String,
        sortOrder: ShelfSortOrder
    ) -> [MangaItem] {
        var result = books

        if let shelfId {
            result = result.filter { $0.shelfIds.contains(shelfId) }
        }

        switch filter {
        case .all: break
        case .unread: result = result.filter(\.isUnread)
        case .reading: result = result.filter(\.isReading)
        case .completed: result = result.filter(\.isCompleted)
        case .favorites: result = result.filter(\.isFavorite)
        case .downloaded: result = result.filter { downloadManager.isDownloaded($0) }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            result = result.filter {
                $0.title.lowercased().contains(query) ||
                ($0.author?.lowercased().contains(query) ?? false) ||
                ($0.seriesName?.lowercased().contains(query) ?? false) ||
                $0.tags.contains(where: { $0.lowercased().contains(query) })
            }
        }

        switch sortOrder {
        case .recentlyRead:
            result.sort { ($0.lastReadDate ?? $0.dateAdded) > ($1.lastReadDate ?? $1.dateAdded) }
        case .titleAscending:
            result.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        case .titleDescending:
            result.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedDescending }
        case .dateAddedNewest:
            result.sort { $0.dateAdded > $1.dateAdded }
        case .authorAscending:
            result.sort { ($0.displayAuthor ?? "ん").localizedStandardCompare($1.displayAuthor ?? "ん") == .orderedAscending }
        case .yearNewest:
            result.sort { ($0.publicationYear ?? 0) > ($1.publicationYear ?? 0) }
        case .yearOldest:
            result.sort { ($0.publicationYear ?? 9999) < ($1.publicationYear ?? 9999) }
        }

        return result
    }

    /// Groups books by Author, Genre, or Publication Year for Apple Books-style categorized shelves.
    public func groupBooks(_ items: [MangaItem], by grouping: ShelfGrouping) -> [MangaSeriesGroup] {
        switch grouping {
        case .series:
            return groupIntoSeries(items)
        case .author:
            let unknownAuthor = ShioriL10n.text("作者不明")
            var bucket: [String: [MangaItem]] = [:]
            var spellingCounts: [String: [String: Int]] = [:]

            for book in items {
                let authors = book.normalizedAuthors
                if authors.isEmpty {
                    bucket[unknownAuthor, default: []].append(book)
                } else {
                    for author in authors {
                        let key = MangaItem.authorGroupingKey(for: author)
                        bucket[key, default: []].append(book)
                        spellingCounts[key, default: [:]][author, default: 0] += 1
                    }
                }
            }

            return bucket.map { key, books in
                let displayName: String
                if key == unknownAuthor {
                    displayName = unknownAuthor
                } else {
                    // Pick the most frequent spelling across books (preferring spaced variant on tie)
                    displayName = spellingCounts[key]?.max { lhs, rhs in
                        if lhs.value != rhs.value { return lhs.value < rhs.value }
                        return lhs.key.count < rhs.key.count
                    }?.key ?? key
                }
                let sorted = books.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
                return MangaSeriesGroup(id: "author-\(key)", name: displayName, books: sorted)
            }.sorted { lhs, rhs in
                if lhs.name == unknownAuthor { return false }
                if rhs.name == unknownAuthor { return true }
                if lhs.books.count != rhs.books.count {
                    return lhs.books.count > rhs.books.count
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .genre:
            let otherGenre = ShioriL10n.text("その他")
            var bucket: [String: [MangaItem]] = [:]
            for book in items {
                let keys: [String]
                if !book.genres.isEmpty {
                    keys = book.genres
                } else if !book.tags.isEmpty {
                    keys = book.tags
                } else if let imprint = book.inferredImprint {
                    keys = [imprint]
                } else {
                    keys = [otherGenre]
                }
                for key in keys {
                    bucket[key, default: []].append(book)
                }
            }
            return bucket.map { name, books in
                let sorted = books.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
                return MangaSeriesGroup(id: "genre-\(name)", name: name, books: sorted)
            }.sorted { lhs, rhs in
                if lhs.name == otherGenre { return false }
                if rhs.name == otherGenre { return true }
                return lhs.books.count > rhs.books.count
            }
        case .year:
            let unknownYear = ShioriL10n.text("発行年不明")
            let grouped = Dictionary(grouping: items) { book -> String in
                if let y = book.publicationYear { return ShioriL10n.text("\(y)年") }
                return unknownYear
            }
            return grouped.map { name, books in
                let sorted = books.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
                return MangaSeriesGroup(id: "year-\(name)", name: name, books: sorted)
            }.sorted { lhs, rhs in
                if lhs.name == unknownYear { return false }
                if rhs.name == unknownYear { return true }
                return lhs.name > rhs.name
            }
        case .none:
            return items.map { MangaSeriesGroup(id: $0.id, name: $0.displayTitle, books: [$0]) }
        }
    }

    /// Recently added series ordered by newest `dateAdded` (Jellyfin `DateCreated` or local import time).
    public func recentlyAddedSeries(limit: Int = 12) -> [MangaSeriesGroup] {
        let groups = groupIntoSeries(books)
        return groups
            .sorted { lhs, rhs in
                let lDate = lhs.books.map(\.dateAdded).max() ?? .distantPast
                let rDate = rhs.books.map(\.dateAdded).max() ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Personalized unread/unstarted series recommendations based on favorited & read authors/genres/imprints,
    /// diversified across authors with a stable daily tie-breaker.
    public func recommendedSeries(limit: Int = 12) -> [MangaSeriesGroup] {
        let allGroups = groupIntoSeries(books)
        guard !allGroups.isEmpty else { return [] }

        let engagedBooks = books.filter { $0.isFavorite || $0.lastReadDate != nil || $0.isCompleted }
        let likedAuthors = Set(engagedBooks.flatMap { $0.normalizedAuthors.map(MangaItem.authorGroupingKey(for:)) })
        let likedGenres = Set(engagedBooks.flatMap { $0.genres.map { $0.lowercased() } })
        let likedImprints = Set(engagedBooks.compactMap { $0.inferredImprint?.lowercased() })

        // Prefer unstarted/unread series; fall back to all series if everything is started
        let unreadGroups = allGroups.filter { group in
            group.books.allSatisfy { $0.isUnread }
        }
        let candidates = unreadGroups.isEmpty ? allGroups : unreadGroups

        let daySeed = UInt64(Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 1)

        func stableScore(_ group: MangaSeriesGroup) -> (Int, UInt64) {
            var score = 0
            let groupAuthors = Set(group.books.flatMap { $0.normalizedAuthors.map(MangaItem.authorGroupingKey(for:)) })
            if !groupAuthors.isDisjoint(with: likedAuthors) { score += 50 }
            let groupGenres = Set(group.books.flatMap { $0.genres.map { $0.lowercased() } })
            if !groupGenres.isDisjoint(with: likedGenres) { score += 25 }
            let groupImprints = Set(group.books.compactMap { $0.inferredImprint?.lowercased() })
            if !groupImprints.isDisjoint(with: likedImprints) { score += 15 }
            if group.books.count >= 2 { score += 10 }
            if group.representativeBook?.primaryImageTag != nil { score += 5 }

            var h: UInt64 = 14695981039346656037 ^ daySeed
            for byte in group.id.utf8 {
                h ^= UInt64(byte)
                h = h &* 1099511628211
            }
            return (score, h)
        }

        let ranked = candidates
            .map { (group: $0, key: stableScore($0)) }
            .sorted { lhs, rhs in
                if lhs.key.0 != rhs.key.0 { return lhs.key.0 > rhs.key.0 }
                return lhs.key.1 < rhs.key.1
            }

        var pool: [MangaSeriesGroup] = []
        var authorCounts: [String: Int] = [:]
        var imprintCounts: [String: Int] = [:]
        var genreCounts: [String: Int] = [:]
        for entry in ranked {
            if pool.count >= limit { break }
            let rep = entry.group.representativeBook
            let primaryAuthorKey = rep?.normalizedAuthors.first.map(MangaItem.authorGroupingKey(for:))
            let primaryImprintKey = rep?.inferredImprint?.lowercased()
            let primaryGenreKey = rep?.genres.first?.lowercased()

            if let key = primaryAuthorKey, authorCounts[key, default: 0] >= 2 {
                continue
            }
            if let key = primaryImprintKey, imprintCounts[key, default: 0] >= 2 {
                continue
            }
            if let key = primaryGenreKey, genreCounts[key, default: 0] >= 2 {
                continue
            }
            pool.append(entry.group)
            if let key = primaryAuthorKey { authorCounts[key, default: 0] += 1 }
            if let key = primaryImprintKey { imprintCounts[key, default: 0] += 1 }
            if let key = primaryGenreKey { genreCounts[key, default: 0] += 1 }
        }

        // Interleave so adjacent cards never share the same imprint or author when alternatives exist
        var selected: [MangaSeriesGroup] = []
        var remaining = pool
        while !remaining.isEmpty {
            let lastImprint = selected.last?.representativeBook?.inferredImprint?.lowercased()
            let lastAuthor = selected.last?.representativeBook?.normalizedAuthors.first.map(MangaItem.authorGroupingKey(for:))
            if let nextIdx = remaining.firstIndex(where: { group in
                let imp = group.representativeBook?.inferredImprint?.lowercased()
                let auth = group.representativeBook?.normalizedAuthors.first.map(MangaItem.authorGroupingKey(for:))
                let sameImprint = (lastImprint != nil && imp == lastImprint)
                let sameAuthor = (lastAuthor != nil && auth == lastAuthor)
                return !sameImprint && !sameAuthor
            }) {
                selected.append(remaining.remove(at: nextIdx))
            } else {
                selected.append(remaining.removeFirst())
            }
        }
        return selected
    }

    /// Deterministic random selection of series driven by `seed` so SwiftUI views stay stable until shuffled.
    public func randomSeries(seed: UInt64, limit: Int = 12) -> [MangaSeriesGroup] {
        var groups = groupIntoSeries(books)
        guard groups.count > 1 else { return groups }
        var state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
        func nextRandom() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        for i in stride(from: groups.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            if i != j {
                groups.swapAt(i, j)
            }
        }
        return Array(groups.prefix(limit))
    }

    public func groupIntoSeries(_ items: [MangaItem]) -> [MangaSeriesGroup] {
        let grouped = Dictionary(grouping: items) { $0.displaySeriesName }
        let groups: [MangaSeriesGroup] = grouped.map { name, books in
            let sortedBooks = books.sorted { lhs, rhs in
                if let lv = lhs.volumeNumber, let rv = rhs.volumeNumber, lv != rv {
                    return lv < rv
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            return MangaSeriesGroup(id: name, name: name, books: sortedBooks)
        }
        return groups.sorted { lhs, rhs in
            if lhs.latestActivityDate != rhs.latestActivityDate {
                return lhs.latestActivityDate > rhs.latestActivityDate
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
