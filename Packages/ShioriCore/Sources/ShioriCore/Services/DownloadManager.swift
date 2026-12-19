import Foundation
import Observation

/// Per-book observable download state. A SwiftUI view that reads `progress.state` is invalidated only
/// when *this* book's download state changes — never by other books' progress ticks.
@Observable
@MainActor
public final class BookDownloadProgress: Identifiable {
    public let id: String
    public internal(set) var state: DownloadState

    public init(bookId: String, state: DownloadState = .notDownloaded) {
        self.id = bookId
        self.state = state
    }

    public var bookId: String { id }

    public var fraction: Double {
        switch state {
        case .downloading(let progress): return progress
        case .downloaded: return 1.0
        default: return 0.0
        }
    }

    public var isDownloading: Bool {
        if case .downloading = state { return true }
        return false
    }

    /// Assigns only when the value actually changes (avoids spurious Observation notifications).
    func set(_ newState: DownloadState) {
        if state != newState { state = newState }
    }
}

@Observable
@MainActor
public final class DownloadManager: NSObject {
    /// Number of in-flight downloads (observable, changes only on start / finish / cancel).
    public private(set) var activeDownloadCount: Int = 0
    /// Cached total bytes in `booksDirectory`. Updated incrementally on download / import / delete and fully
    /// re-scanned in the background by `refreshLocalFileIndex()` (call on foreground return).
    public private(set) var downloadedBytes: Int64 = 0
    /// Bumped whenever the set of local files changes (download finished, import, delete, re-scan).
    public private(set) var localFilesRevision: Int = 0

    @ObservationIgnored private var progressById: [String: BookDownloadProgress] = [:]
    @ObservationIgnored private var activeTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var activeCompressionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var downloadQualityById: [String: DownloadQuality] = [:]
    @ObservationIgnored private var taskToBookId: [Int: String] = [:]
    @ObservationIgnored private var completionHandlers: [String: (Result<URL, Error>) -> Void] = [:]
    /// In-memory set of file names inside `booksDirectory` so `isDownloaded(_:)` never `stat()`s on scroll/render.
    @ObservationIgnored private var cachedFileNames: Set<String> = []
    /// File-name stems (`"<bookId>"` for `"<bookId>.epub"`) for `progress(for bookId:)` lookups without an item.
    @ObservationIgnored private var cachedFileStems: Set<String> = []
    /// Expected on-disk file name per book (recorded when a progress object is created from a `MangaItem`).
    @ObservationIgnored private var expectedFileNameById: [String: String] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Thread-safe throttle box for URLSession progress callbacks.
    @ObservationIgnored private nonisolated let progressThrottle = DownloadProgressThrottle()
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
            self.applyFileNames(scan.names)
            if self.downloadedBytes != scan.totalBytes { self.downloadedBytes = scan.totalBytes }
            self.localFilesRevision &+= 1
            for (bookId, progress) in self.progressById where self.activeTasks[bookId] == nil && self.activeCompressionTasks[bookId] == nil {
                if case .failed = progress.state { continue }
                let onDisk = self.expectedFileNameById[bookId].map(self.cachedFileNames.contains) ?? self.cachedFileStems.contains(bookId)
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
            options: [.skipsHiddenFiles]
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
                if activeTasks[item.id] == nil, activeCompressionTasks[item.id] == nil, cachedFileNames.contains(fileName) { existing.set(.downloaded) }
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
        let created = BookDownloadProgress(bookId: bookId, state: cachedFileStems.contains(bookId) ? .downloaded : .notDownloaded)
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

    private func refreshActiveDownloadCount() {
        let count = activeTasks.count + activeCompressionTasks.count
        if activeDownloadCount != count { activeDownloadCount = count }
    }

    public func startDownload(
        item: MangaItem,
        jellyfinClient: JellyfinClient,
        quality: DownloadQuality = .original,
        onComplete: @escaping (Result<URL, Error>) -> Void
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
                    self.downloadedBytes = max(0, self.downloadedBytes - delta)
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

    // MARK: - Delegate Hops (main actor)

    fileprivate func handleProgress(taskId: Int, fraction: Double) {
        guard let bookId = taskToBookId[taskId] else { return }
        let quality = downloadQualityById[bookId] ?? .original
        let displayFraction = quality == .original ? fraction : fraction * 0.85
        progressById[bookId]?.set(.downloading(progress: displayFraction))
    }

    fileprivate func handleFinished(taskId: Int, staged: Result<(url: URL, size: Int64), Error>) {
        progressThrottle.clear(taskId: taskId)
        guard let bookId = taskToBookId.removeValue(forKey: taskId) else {
            if case .success(let file) = staged { try? FileManager.default.removeItem(at: file.url) }
            return
        }
        activeTasks.removeValue(forKey: bookId)
        let quality = downloadQualityById.removeValue(forKey: bookId) ?? .original
        let handler = completionHandlers.removeValue(forKey: bookId)
        let progress = progressById[bookId]

        switch staged {
        case .success(let file):
            if quality == .original {
                refreshActiveDownloadCount()
                commitDownloadedFile(bookId: bookId, sourceURL: file.url, size: file.size, progress: progress, handler: handler)
                return
            }

            // Re-encode EPUB images off the main thread using Apple's ImageIO media engine,
            // sizing each page to match this device's native display density.
            let displayProfile = DeviceDisplayProfile.current()
            progress?.set(.downloading(progress: 0.85))
            let throttleKey = -abs(taskId + 1)
            let compressTask = Task { [weak self] in
                let compressedURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString)-opt.epub")
                let outcome: Result<(url: URL, size: Int64), Error> = await Task.detached(priority: .utility) {
                    do {
                        let result = try EPUBCompressor.compress(
                            inputURL: file.url,
                            outputURL: compressedURL,
                            quality: quality,
                            displayProfile: displayProfile,
                            onProgress: { [weak self] p in
                                guard let self else { return }
                                let mapped = 0.85 + min(max(p, 0.0), 1.0) * 0.15
                                guard self.progressThrottle.shouldEmit(taskId: throttleKey, progress: mapped) else { return }
                                Task { @MainActor [weak self] in
                                    self?.progressById[bookId]?.set(.downloading(progress: mapped))
                                }
                            }
                        )
                        // Only keep the compressed file if it is actually smaller than the original.
                        if result.compressedBytes > 0 && result.compressedBytes < file.size {
                            try? FileManager.default.removeItem(at: file.url)
                            return .success((compressedURL, result.compressedBytes))
                        } else {
                            try? FileManager.default.removeItem(at: compressedURL)
                            return .success((file.url, file.size))
                        }
                    } catch is CancellationError {
                        try? FileManager.default.removeItem(at: compressedURL)
                        try? FileManager.default.removeItem(at: file.url)
                        return .failure(CancellationError())
                    } catch {
                        // Fall back cleanly to the original downloaded EPUB so downloads never fail on odd archives.
                        try? FileManager.default.removeItem(at: compressedURL)
                        return .success((file.url, file.size))
                    }
                }.value

                guard let self else {
                    if case .success(let out) = outcome { try? FileManager.default.removeItem(at: out.url) }
                    return
                }
                self.progressThrottle.clear(taskId: throttleKey)
                self.activeCompressionTasks.removeValue(forKey: bookId)
                self.refreshActiveDownloadCount()

                switch outcome {
                case .success(let finalFile):
                    self.commitDownloadedFile(
                        bookId: bookId,
                        sourceURL: finalFile.url,
                        size: finalFile.size,
                        progress: progress,
                        handler: handler
                    )
                case .failure(let error):
                    if error is CancellationError {
                        progress?.set(.notDownloaded)
                    } else {
                        progress?.set(.failed(error.localizedDescription))
                        handler?(.failure(error))
                    }
                }
            }
            activeCompressionTasks[bookId] = compressTask
            refreshActiveDownloadCount()
        case .failure(let error):
            refreshActiveDownloadCount()
            progress?.set(.failed(error.localizedDescription))
            handler?(.failure(error))
        }
    }

    private func commitDownloadedFile(
        bookId: String,
        sourceURL: URL,
        size: Int64,
        progress: BookDownloadProgress?,
        handler: ((Result<URL, Error>) -> Void)?
    ) {
        let dest = booksDirectory.appendingPathComponent("\(bookId).epub")
        do {
            var replacedBytes: Int64 = 0
            if FileManager.default.fileExists(atPath: dest.path) {
                replacedBytes = Int64((try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: sourceURL, to: dest)
            let inserted = cachedFileNames.insert(dest.lastPathComponent).inserted
            if inserted {
                downloadedBytes += size
            } else {
                downloadedBytes = max(0, downloadedBytes - replacedBytes + size)
            }
            cachedFileStems.insert(bookId)
            expectedFileNameById[bookId] = dest.lastPathComponent
            localFilesRevision &+= 1
            progress?.set(.downloaded)
            handler?(.success(dest))
        } catch {
            try? FileManager.default.removeItem(at: sourceURL)
            progress?.set(.failed(error.localizedDescription))
            handler?(.failure(error))
        }
    }

    fileprivate func handleFailure(taskId: Int, error: Error) {
        progressThrottle.clear(taskId: taskId)
        guard let bookId = taskToBookId.removeValue(forKey: taskId) else { return }
        activeTasks.removeValue(forKey: bookId)
        downloadQualityById.removeValue(forKey: bookId)
        refreshActiveDownloadCount()
        let handler = completionHandlers.removeValue(forKey: bookId)
        if (error as NSError).code == NSURLErrorCancelled {
            progressById[bookId]?.set(.notDownloaded)
        } else {
            progressById[bookId]?.set(.failed(error.localizedDescription))
            handler?(.failure(error))
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskId = downloadTask.taskIdentifier
        let fraction = totalBytesExpectedToWrite > 0
            ? min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
            : 0.0
        guard progressThrottle.shouldEmit(taskId: taskId, progress: fraction) else { return }
        Task { @MainActor in
            self.handleProgress(taskId: taskId, fraction: fraction)
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskId = downloadTask.taskIdentifier
        // The system deletes `location` when this method returns, so stage it synchronously (off main).
        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        let staged: Result<(url: URL, size: Int64), Error>
        do {
            try FileManager.default.moveItem(at: location, to: tempCopy)
            let size = Int64((try? tempCopy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            staged = .success((tempCopy, size))
        } catch {
            staged = .failure(error)
        }
        Task { @MainActor in
            self.handleFinished(taskId: taskId, staged: staged)
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let taskId = task.taskIdentifier
        Task { @MainActor in
            self.handleFailure(taskId: taskId, error: error)
        }
    }
}

/// Lock-protected progress throttle shared with URLSession's delegate queue.
///
/// An update is emitted when it is the first for the task, when the download is complete (`progress >= 1`),
/// or when **both** at least 120 ms have elapsed **and** progress advanced by at least 2 % since the last emit.
final class DownloadProgressThrottle: @unchecked Sendable {
    static let minInterval: CFAbsoluteTime = 0.12
    static let minDelta: Double = 0.02

    private let lock = NSLock()
    private var lastEmit: [Int: (time: CFAbsoluteTime, progress: Double)] = [:]

    func shouldEmit(taskId: Int, progress: Double, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let prev = lastEmit[taskId], progress < 1.0 {
            let elapsed = now - prev.time
            let delta = abs(progress - prev.progress)
            guard elapsed >= Self.minInterval && delta >= Self.minDelta else {
                return false
            }
        }
        lastEmit[taskId] = (now, progress)
        return true
    }

    func clear(taskId: Int) {
        lock.lock()
        lastEmit.removeValue(forKey: taskId)
        lock.unlock()
    }
}
