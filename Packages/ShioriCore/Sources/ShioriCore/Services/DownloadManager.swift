import Foundation
import Observation

@Observable
@MainActor
public final class DownloadManager: NSObject {
    /// Number of in-flight downloads (observable, changes only on start / finish / cancel).
    public private(set) var activeDownloadCount: Int = 0
    /// Cached total bytes in `booksDirectory`. Updated incrementally on download / import / delete and fully
    /// re-scanned in the background by `refreshLocalFileIndex()` (call on foreground return).
    public internal(set) var downloadedBytes: Int64 = 0
    /// Bumped whenever the set of local files changes (download finished, import, delete, re-scan).
    public internal(set) var localFilesRevision: Int = 0

    @ObservationIgnored var progressById: [String: BookDownloadProgress] = [:]
    @ObservationIgnored var activeTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored var activeCompressionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var downloadQualityById: [String: DownloadQuality] = [:]
    @ObservationIgnored var taskToBookId: [Int: String] = [:]
    @ObservationIgnored var completionHandlers: [String: (Result<URL, Error>) -> Void] = [:]
    /// In-memory set of file names inside `booksDirectory` so `isDownloaded(_:)` never `stat()`s on scroll/render.
    @ObservationIgnored var cachedFileNames: Set<String> = []
    /// File-name stems (`"<bookId>"` for `"<bookId>.epub"`) for `progress(for bookId:)` lookups without an item.
    @ObservationIgnored var cachedFileStems: Set<String> = []
    /// Expected on-disk file name per book (recorded when a progress object is created from a `MangaItem`).
    @ObservationIgnored var expectedFileNameById: [String: String] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Thread-safe throttle box for URLSession progress callbacks.
    @ObservationIgnored nonisolated let progressThrottle = DownloadProgressThrottle()
    @ObservationIgnored private lazy var downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    @ObservationIgnored public let booksDirectory: URL

    /// - Parameter booksDirectory: Override for tests (e.g. a temporary directory). Defaults to `Documents/ShioriBooks`.
    public init(booksDirectory: URL? = nil) {
        if let booksDirectory {
            self.booksDirectory = booksDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.booksDirectory = docs.appendingPathComponent("ShioriBooks", isDirectory: true)
        }
        super.init()
        try? FileManager.default.createDirectory(at: self.booksDirectory, withIntermediateDirectories: true)
        // Name listing only (no per-file stat); sizes are computed asynchronously.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: self.booksDirectory.path)) ?? []
        applyFileNames(Set(names))
        refreshLocalFileIndex()
    }

    // MARK: - Local File Index

    private func applyFileNames(_ names: Set<String>) {
        cachedFileNames = names
        cachedFileStems = Set(names.map { ($0 as NSString).deletingPathExtension })
    }

    /// Re-scans `booksDirectory` (names + sizes) off the main thread, then refreshes `downloadedBytes`
    /// and the states of already-materialized `BookDownloadProgress` objects. Call on foreground return.
    public func refreshLocalFileIndex() {
        let directory = booksDirectory
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            let scan = await Self.scanDirectory(directory)
            guard !Task.isCancelled, let self else { return }
            applyFileNames(scan.names)
            if downloadedBytes != scan.totalBytes { downloadedBytes = scan.totalBytes }
            localFilesRevision &+= 1
            for (bookId, progress) in progressById where activeTasks[bookId] == nil && activeCompressionTasks[bookId] == nil {
                if case .failed = progress.state { continue }
                let onDisk = self.expectedFileNameById[bookId].map(self.cachedFileNames.contains) ?? self.cachedFileStems
                    .contains(bookId)
                progress.set(onDisk ? .downloaded : .notDownloaded)
            }
        }
    }

    /// Back-compat alias for `refreshLocalFileIndex()`.
    public func refreshCachedFileIndex() {
        refreshLocalFileIndex()
    }

    private nonisolated static func scanDirectory(_ directory: URL) async -> (names: Set<String>, totalBytes: Int64) {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles],
        )) ?? []
        var names = Set<String>()
        var total: Int64 = 0
        for url in urls {
            names.insert(url.lastPathComponent)
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return (names, total)
    }

    private nonisolated static func fileSize(at url: URL) async -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Registers a file that was just written into `booksDirectory` (import / sample seed).
    public func registerLocalFile(named fileName: String, bookId: String? = nil, sizeBytes: Int64? = nil) {
        let inserted = cachedFileNames.insert(fileName).inserted
        cachedFileStems.insert((fileName as NSString).deletingPathExtension)
        if inserted {
            localFilesRevision &+= 1
            if let sizeBytes {
                downloadedBytes += sizeBytes
            } else {
                let url = booksDirectory.appendingPathComponent(fileName)
                Task { [weak self] in
                    let size = await Self.fileSize(at: url)
                    self?.downloadedBytes += size
                }
            }
        }
        if let bookId {
            expectedFileNameById[bookId] = fileName
            progressById[bookId]?.set(.downloaded)
        }
    }

    // MARK: - Lookups

    public func localURL(for item: MangaItem) -> URL? {
        if let fileName = item.localFileName {
            return booksDirectory.appendingPathComponent(fileName)
        }
        let defaultName = "\(item.id).\(item.fileExtension)"
        if cachedFileNames.contains(defaultName) {
            return booksDirectory.appendingPathComponent(defaultName)
        }
        if item.fileExtension != "epub", cachedFileNames.contains("\(item.id).epub") {
            return booksDirectory.appendingPathComponent("\(item.id).epub")
        }
        return nil
    }

    private func fileExists(for item: MangaItem) -> Bool {
        if let fileName = item.localFileName {
            return cachedFileNames.contains(fileName)
        }
        return cachedFileNames.contains("\(item.id).\(item.fileExtension)") || cachedFileNames.contains("\(item.id).epub")
    }

    /// `true` when the book's file is present locally. Subscribes the caller to `localFilesRevision` only
    /// (not to per-book progress), so list filtering is not invalidated by download progress ticks.
    public func hasLocalFile(_ item: MangaItem) -> Bool {
        _ = localFilesRevision
        return fileExists(for: item)
    }

    /// Per-book observable progress. Reading `.state` from a view subscribes to this book only.
    public func progress(for item: MangaItem) -> BookDownloadProgress {
        if let existing = progressById[item.id] {
            if let fileName = item.localFileName, expectedFileNameById[item.id] != fileName {
                expectedFileNameById[item.id] = fileName
                if activeTasks[item.id] == nil, activeCompressionTasks[item.id] == nil,
                   cachedFileNames.contains(fileName) { existing.set(.downloaded) }
            }
            return existing
        }
        expectedFileNameById[item.id] = item.localFileName ?? "\(item.id).\(item.fileExtension)"
        let created = BookDownloadProgress(bookId: item.id, state: fileExists(for: item) ? .downloaded : .notDownloaded)
        progressById[item.id] = created
        return created
    }

    /// Per-book observable progress when only the ID is known. Prefer `progress(for: MangaItem)` when the item is
    /// available (it resolves custom `localFileName`s precisely).
    public func progress(for bookId: String) -> BookDownloadProgress {
        if let existing = progressById[bookId] { return existing }
        let created = BookDownloadProgress(
            bookId: bookId,
            state: cachedFileStems.contains(bookId) ? .downloaded : .notDownloaded,
        )
        progressById[bookId] = created
        return created
    }

    /// Observation-friendly: subscribes the caller to this book's `BookDownloadProgress` only.
    public func isDownloaded(_ item: MangaItem) -> Bool {
        progress(for: item).state.isDownloaded
    }

    /// Observation-friendly: subscribes the caller to this book's `BookDownloadProgress` only.
    public func state(for item: MangaItem) -> DownloadState {
        progress(for: item).state
    }

    /// Back-compat snapshot of all non-idle states (not observation-granular; avoid in views).
    public var states: [String: DownloadState] {
        _ = localFilesRevision
        var result: [String: DownloadState] = [:]
        for (id, progress) in progressById where progress.state != .notDownloaded {
            result[id] = progress.state
        }
        return result
    }

    /// Cached byte count (no disk I/O). See `downloadedBytes`.
    public func totalDownloadedBytes() -> Int64 {
        downloadedBytes
    }

    // MARK: - Download Lifecycle

    func refreshActiveDownloadCount() {
        let count = activeTasks.count + activeCompressionTasks.count
        if activeDownloadCount != count { activeDownloadCount = count }
    }

    public func startDownload(
        item: MangaItem,
        jellyfinClient: JellyfinClient,
        quality: DownloadQuality = .original,
        onComplete: @escaping (Result<URL, Error>) -> Void,
    ) {
        let progress = progress(for: item)
        guard let jfItemId = item.jellyfinItemId else {
            onComplete(.failure(JellyfinError.invalidURL))
            return
        }
        if activeTasks[item.id] != nil || activeCompressionTasks[item.id] != nil {
            return
        }
        do {
            let request = try jellyfinClient.downloadURLRequest(for: jfItemId)
            let task = downloadSession.downloadTask(with: request)
            activeTasks[item.id] = task
            downloadQualityById[item.id] = quality
            refreshActiveDownloadCount()
            taskToBookId[task.taskIdentifier] = item.id
            completionHandlers[item.id] = onComplete
            progress.set(.downloading(progress: 0.0))
            task.resume()
        } catch {
            progress.set(.failed(error.localizedDescription))
            onComplete(.failure(error))
        }
    }

    public func cancelDownload(bookId: String) {
        if let task = activeTasks.removeValue(forKey: bookId) {
            taskToBookId.removeValue(forKey: task.taskIdentifier)
            progressThrottle.clear(taskId: task.taskIdentifier)
            task.cancel()
        }
        if let compressTask = activeCompressionTasks.removeValue(forKey: bookId) {
            compressTask.cancel()
        }
        downloadQualityById.removeValue(forKey: bookId)
        refreshActiveDownloadCount()
        completionHandlers.removeValue(forKey: bookId)
        progressById[bookId]?.set(.notDownloaded)
    }

    public func deleteDownloadedFile(for item: MangaItem) {
        if let url = localURL(for: item) {
            let name = url.lastPathComponent
            if cachedFileNames.remove(name) != nil {
                cachedFileStems.remove((name as NSString).deletingPathExtension)
                localFilesRevision &+= 1
                let knownSize = item.fileSizeBytes
                Task { [weak self] in
                    let size = await Self.removeFile(at: url)
                    guard let self else { return }
                    let delta = size ?? knownSize ?? 0
                    downloadedBytes = max(0, downloadedBytes - delta)
                }
            }
        }
        progressById[item.id]?.set(.notDownloaded)
    }

    /// Removes a file off the main thread and returns its size (if it existed).
    private nonisolated static func removeFile(at url: URL) async -> Int64? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        try? FileManager.default.removeItem(at: url)
        return size
    }
}
