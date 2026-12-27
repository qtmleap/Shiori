import Foundation
import Observation

/// Names and total size of the files in `DownloadManager.booksDirectory`.
struct LocalFileScan: Sendable {
    let names: Set<String>
    let totalBytes: Int64
}

/// Downloads books and keeps track of the local files.
///
/// An attempt passes through `pendingQueue` → `activeTasks` (at most `maxConcurrentDownloads`) → `processingQueue` →
/// `activeCompressionTasks` (at most `maxConcurrentProcessing`) and is then committed. See `DownloadManager+Queue.swift`
/// for the queues, `+SessionDelegate` for transfers and `+LocalFiles` for the file index.
@Observable
@MainActor
public final class DownloadManager: NSObject {
    public static let backgroundSessionIdentifier = "jp.qleap.shiori.downloads"
    public static let maxConcurrentDownloads = 3
    public static let maxConcurrentProcessing = 1

    /// Number of queued and running downloads (observable, changes only on start / finish / cancel).
    public private(set) var activeDownloadCount: Int = 0
    /// Cached total bytes in `booksDirectory`. Updated incrementally on download / import / delete and fully
    /// re-scanned in the background by `refreshLocalFileIndex()` (call on foreground return).
    public internal(set) var downloadedBytes: Int64 = 0
    /// Bumped whenever the set of local file names changes (download finished, import, delete, re-scan).
    public internal(set) var localFilesRevision: Int = 0

    // MARK: Attempts

    @ObservationIgnored var progressById: [String: BookDownloadProgress] = [:]
    /// The current attempt per book, from the request until it is committed, failed or cancelled.
    @ObservationIgnored var attempts: [String: PersistedDownloadAttempt] = [:]
    @ObservationIgnored var pendingQueue: [QueuedDownload] = []
    @ObservationIgnored var activeTasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored var taskToAttempt: [Int: DownloadAttempt] = [:]
    @ObservationIgnored var processingQueue: [PendingProcessingItem] = []
    @ObservationIgnored var activeCompressionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var completionHandlers: [String: (Result<URL, Error>) -> Void] = [:]
    @ObservationIgnored let ledger: DownloadTransferLedger
    /// Once set, only attempts of this account are accepted (`.some(nil)` = nobody's).
    @ObservationIgnored var acceptedScope: JellyfinLibraryScope??
    /// Bumped per book whenever a download starts, is cancelled or its file is deleted. Outlives the attempt token, so
    /// work that continues after the attempt ended can tell whether its result still applies.
    @ObservationIgnored private var downloadGenerations: [String: Int] = [:]
    @ObservationIgnored var lastAppliedQualityById: [String: DownloadQuality] = [:]

    // MARK: Results

    /// Called for every downloaded file that was put in place, including transfers finished while the app was not
    /// running. Awaited before the system is told that the background events were handled. What could not be made durable
    /// by then is repeated from the ledger's completion record. `LibraryStore` installs it.
    @ObservationIgnored public var onBackgroundDownloadCommitted: (@MainActor (DownloadCompletionResult) async -> Void)?
    /// Called for every failed attempt except cancelled ones. `LibraryStore` installs it.
    @ObservationIgnored var onDownloadFailed: (@MainActor (_ bookId: String, _ error: any Error) -> Void)?
    /// Called when a re-scan found other files than were known. `LibraryStore` installs it.
    @ObservationIgnored var onLocalFilesRescanned: (@MainActor () -> Void)?
    /// Called with the access token of a download request the server answered with HTTP 401. `LibraryStore` installs it.
    @ObservationIgnored var onAuthenticationRefused: (@MainActor (_ accessToken: String) -> Void)?
    @ObservationIgnored var pendingBackgroundFinalizations = 0
    @ObservationIgnored var backgroundCompletionHandlers: [@MainActor () -> Void] = []
    @ObservationIgnored var didFinishBackgroundEvents = false

    /// Test seam: gate or replace post-download validation.
    @ObservationIgnored var validateBook: @Sendable (URL) throws -> ValidatedBookMetadata = {
        try DownloadValidator.validateBookFile(at: $0)
    }

    // MARK: Local Files

    /// In-memory set of file names inside `booksDirectory` so `isDownloaded(_:)` never `stat()`s on scroll/render.
    @ObservationIgnored var cachedFileNames: Set<String> = []
    /// File-name stems (`"<bookId>"` for `"<bookId>.epub"`) for `progress(for bookId:)` lookups without an item.
    @ObservationIgnored var cachedFileStems: Set<String> = []
    /// Expected on-disk file name per book (recorded when a progress object is created from a `MangaItem`).
    @ObservationIgnored var expectedFileNameById: [String: String] = [:]
    /// Bumped whenever this process adds, replaces or deletes a local file, so a directory scan that started earlier can
    /// tell that its result is stale.
    @ObservationIgnored var localMutationGeneration: UInt64 = 0
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    /// Test seam: gate the scan of `booksDirectory`.
    @ObservationIgnored var scanLocalFiles: @Sendable (URL) async -> LocalFileScan = { await DownloadManager.scanDirectory($0) }
    @ObservationIgnored public let booksDirectory: URL

    // MARK: Session

    /// Thread-safe throttle box for URLSession progress callbacks.
    @ObservationIgnored nonisolated let progressThrottle = DownloadProgressThrottle()
    /// Delegate callbacks in the order they arrived; handled one by one on the main actor.
    @ObservationIgnored nonisolated let delegateEvents: AsyncStream<DownloadDelegateEvent>.Continuation
    /// `false` until the transfers that survived a relaunch are known; no new ones start before that.
    @ObservationIgnored var hasReconciledSurvivors: Bool
    /// Builds the requests of downloads that have to be repeated (see `resumeWaitingDownloads(with:)`).
    @ObservationIgnored weak var resumingClient: JellyfinClient?
    @ObservationIgnored let usesBackgroundSession: Bool
    @ObservationIgnored private let sessionConfiguration: URLSessionConfiguration?
    @ObservationIgnored private(set) var isSessionCreated = false
    @ObservationIgnored private(set) lazy var downloadSession: URLSession = {
        isSessionCreated = true
        let queue = OperationQueue()
        queue.name = "jp.qleap.shiori.downloads.delegate"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return URLSession(configuration: makeSessionConfiguration(), delegate: self, delegateQueue: queue)
    }()

    /// Transfers continue while the app is suspended or terminated only with the defaults (the app's own instance): one
    /// process may use the background session's identifier only once.
    /// - Parameters:
    ///   - booksDirectory: Override for tests (e.g. a temporary directory). Defaults to `Documents/ShioriBooks`.
    ///   - sessionConfiguration: Override for tests (e.g. a mock `URLProtocol`).
    ///   - ledgerURL: Override for tests. Defaults to Application Support for background transfers, else to memory only.
    public init(
        booksDirectory: URL? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        ledgerURL: URL? = nil,
    ) {
        self.sessionConfiguration = sessionConfiguration
        let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        usesBackgroundSession = booksDirectory == nil && sessionConfiguration == nil && !isUnitTest
        hasReconciledSurvivors = !usesBackgroundSession
        ledger = DownloadTransferLedger(
            fileURL: ledgerURL ?? (usesBackgroundSession ? DownloadTransferLedger.defaultFileURL : nil),
        )
        if let booksDirectory {
            self.booksDirectory = booksDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.booksDirectory = docs.appendingPathComponent("ShioriBooks", isDirectory: true)
        }
        let (events, continuation) = AsyncStream.makeStream(of: DownloadDelegateEvent.self)
        delegateEvents = continuation
        super.init()
        Task { [weak self] in
            for await event in events {
                guard let self else { return }
                handle(event)
            }
        }
        try? FileManager.default.createDirectory(at: self.booksDirectory, withIntermediateDirectories: true)
        // Name listing only (no per-file stat); sizes are computed asynchronously.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: self.booksDirectory.path)) ?? []
        applyFileNames(Set(names))
        removeDiscardedFiles(among: names)
        refreshLocalFileIndex()
        if usesBackgroundSession {
            removeOrphanedStagedFiles()
            // Created right away: the system delivers the events of a relaunch to the recreated session.
            let session = downloadSession
            Task { [delegateEvents] in
                let survivors = await session.tasks.2
                // Through the delegate's serial queue: a file that is being staged right now is reported before this.
                session.delegateQueue.addOperation { delegateEvents.yield(.survivorsListed(survivors)) }
            }
        }
    }

    deinit { delegateEvents.finish() }

    private func makeSessionConfiguration() -> URLSessionConfiguration {
        guard usesBackgroundSession else {
            let configuration = sessionConfiguration ?? .default
            configuration.waitsForConnectivity = true
            return configuration
        }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = Self.maxConcurrentDownloads
        return configuration
    }

    // MARK: - Download Lifecycle

    func refreshActiveDownloadCount() {
        let count = activeTasks.count + activeCompressionTasks.count + pendingQueue.count + processingQueue.count
        if activeDownloadCount != count { activeDownloadCount = count }
    }

    func downloadGeneration(for bookId: String) -> Int {
        downloadGenerations[bookId, default: 0]
    }

    /// Quality of the last file committed for the book: `.original` when re-compression was not requested, failed or did
    /// not make the file smaller.
    public func lastCommittedQuality(for bookId: String) -> DownloadQuality {
        lastAppliedQualityById[bookId] ?? .original
    }

    /// Queues a download. Does nothing while the book is already queued, downloading or being processed.
    /// `onComplete` is not called for cancelled downloads.
    public func startDownload(
        item: MangaItem,
        jellyfinClient: JellyfinClient,
        quality: DownloadQuality = .original,
        onComplete: @escaping (Result<URL, Error>) -> Void,
    ) {
        // Also records the name of the book's current file.
        _ = progress(for: item)
        // The file is named after the ID.
        guard let jfItemId = item.jellyfinItemId, (item.id as NSString).lastPathComponent == item.id, item.id != ".." else {
            onComplete(.failure(JellyfinError.invalidURL))
            onDownloadFailed?(item.id, JellyfinError.invalidURL)
            return
        }
        guard !isTransferInFlight(bookId: item.id) else { return }
        // A stale signal must not complete the events of a later background launch.
        if backgroundCompletionHandlers.isEmpty { didFinishBackgroundEvents = false }
        completionHandlers[item.id] = onComplete
        enqueue(PersistedDownloadAttempt(
            bookId: item.id,
            scope: jellyfinClient.session.map(JellyfinLibraryScope.init(session:)),
            quality: quality,
            jellyfinItemId: jfItemId,
            phase: .queued,
        ), with: jellyfinClient)
        refreshActiveDownloadCount()
        startQueuedDownloads()
    }

    /// Makes `attempt` the current one of its book.
    func beginAttempt(_ attempt: PersistedDownloadAttempt) {
        downloadGenerations[attempt.bookId, default: 0] += 1
        attempts[attempt.bookId] = attempt
        let progress = progress(for: attempt.bookId)
        progress.lastErrorMessage = nil
        progress.set(.downloading(progress: 0.0))
    }

    /// Call `startQueuedDownloads()` afterwards.
    func enqueue(_ attempt: PersistedDownloadAttempt, with jellyfinClient: JellyfinClient) {
        let scope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:))
        beginAttempt(attempt)
        // On disk before it waits: the app may be terminated long before its turn.
        ledger.enqueue(attempt)
        pendingQueue.append(QueuedDownload(attempt: attempt) {
            guard jellyfinClient.session.map(JellyfinLibraryScope.init(session:)) == scope else {
                throw JellyfinSnapshotError.sessionChanged
            }
            guard let itemId = attempt.jellyfinItemId else { throw JellyfinError.invalidURL }
            return try jellyfinClient.downloadURLRequest(for: itemId)
        })
    }

    public func cancelDownload(bookId: String) {
        cancelDownload(bookId: bookId, recordTombstone: true)
    }

    func cancelDownload(bookId: String, recordTombstone: Bool) {
        downloadGenerations[bookId, default: 0] += 1
        attempts.removeValue(forKey: bookId)
        let cancelled = ledger.cancel(bookId: bookId, recordTombstone: recordTombstone)
        // Processing cleans up after itself; a file of an earlier launch may not have been taken up yet.
        if case let .staged(fileName) = cancelled?.phase, activeCompressionTasks[bookId] == nil {
            try? FileManager.default.removeItem(at: StagedDownload.directory.appendingPathComponent(fileName))
        }
        if let task = activeTasks.removeValue(forKey: bookId) {
            taskToAttempt.removeValue(forKey: task.taskIdentifier)
            progressThrottle.clear(taskId: task.taskIdentifier)
            task.cancel()
        }
        removeFromQueues(bookIds: [bookId])
        activeCompressionTasks.removeValue(forKey: bookId)?.cancel()
        completionHandlers.removeValue(forKey: bookId)
        restoreLocalState(bookId: bookId)
        continueQueues()
    }
}
