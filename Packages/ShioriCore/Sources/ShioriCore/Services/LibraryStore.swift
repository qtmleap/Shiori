import Foundation
import Observation
import SwiftData
import UIKit

/// Integration coordinator for the library. Owns and wires the focused observable sub-stores:
///
/// | Sub-store | Responsibility | Typical readers |
/// |---|---|---|
/// | `catalog: CatalogStore` | catalog metadata, O(1) indexes, SWR derived groupings, shelves, sync status | Bookshelf /
/// Discover / Series |
/// | `readingState: ReadingStateStore` | per-book `BookReadingState`, history, bookmarks, continue-reading | covers, progress
/// bars, Reader |
/// | `settingsStore: SettingsStore` | `ReaderSettings` + appearance, `UserDefaults` persistence | Settings, Reader, theme |
/// | `downloadManager: DownloadManager` | per-book `BookDownloadProgress`, local files, byte totals | download badges,
/// Downloads |
///
/// Views should read the narrowest sub-store they need. `LibraryStore` keeps the previous facade API
/// (forwarding to the sub-stores) so call sites can migrate incrementally, and performs every mutation
/// (sync, import, progress, delete, bookmarks, shelves) so persistence and index maintenance stay consistent.
@Observable
@MainActor
public final class LibraryStore {
    public let catalog: CatalogStore
    public let readingState: ReadingStateStore
    public let settingsStore: SettingsStore
    public let downloadManager: DownloadManager
    public let jellyfinClient: JellyfinClient
    /// Synchronous main-context SwiftData access (small reads / tests). App writes go through the background writer.
    /// `nil` while the database cannot be opened; replaced when it is reopened or reset.
    @ObservationIgnored public internal(set) var dataStore: ShioriSwiftDataStore?

    /// Batch local EPUB optimization progress (observed by Settings -> Storage & OptimizationProgressSheet).
    public internal(set) var isOptimizingDownloads = false
    public internal(set) var optimizationCompletedCount = 0
    public internal(set) var optimizationTotalCount = 0
    public internal(set) var optimizationItems: [BookOptimizationItem] = []
    public internal(set) var activeOptimizationQuality: DownloadQuality?
    public internal(set) var optimizationTotalOriginalBytes: Int64 = 0
    public internal(set) var optimizationTotalSavedBytes: Int64 = 0
    public internal(set) var optimizationPhase: BatchOptimizationPhase = .idle
    /// Result of the most recent batch; `nil` until one ends and while one is running.
    public internal(set) var lastOptimizationSummary: BatchOptimizationSummary?
    /// Result of the most recent Jellyfin sync attempt (`nil` until one finishes).
    public internal(set) var lastJellyfinSyncOutcome: JellyfinSyncOutcome?

    /// Jellyfin rows of the viewer that are kept out of `catalog`: hidden by a verified full reconciliation because the
    /// server no longer lists them (`remoteMissingSince`), or not downloaded while signed out with the downloads kept. They
    /// stay persisted; bookmarks / history keep referencing them by ID.
    @ObservationIgnored public internal(set) var hiddenRemoteBooks: [String: MangaItem] = [:]

    // MARK: Accounts (see `LibraryStore+AccountIsolation.swift`)

    /// Remote rows of other accounts: stored untouched, never shown, reconciled or sent.
    @ObservationIgnored var inactiveAccountRemoteBooks: [String: MangaItem] = [:]
    /// Remote rows that do not say whose they are. Treated like other accounts' rows until their owner is known.
    @ObservationIgnored var ambiguousLegacyRemoteBooks: [String: MangaItem] = [:]
    /// Incremented synchronously whenever the library switches to another session or is erased; an open reader must
    /// then check that its book is still active.
    public internal(set) var activeSessionRevision = 0
    /// The session the library was last split for.
    @ObservationIgnored var boundSessionEpoch: Int64
    @ObservationIgnored var boundScope: JellyfinLibraryScope?
    /// `nil` until the first sign-in or sign-out.
    @ObservationIgnored var offlineScopePolicy: OfflineScopePolicy? {
        didSet { store(offlineScopePolicy, forKey: Self.offlineRetainedScopeKey) }
    }

    /// The account that unstamped rows of a server belong to, by normalized server URL.
    @ObservationIgnored var legacyVerifiedOwners: [String: JellyfinLibraryScope] {
        didSet { store(legacyVerifiedOwners, forKey: Self.legacyVerifiedOwnersKey) }
    }

    /// The account whose data could not be erased completely, so that trying again works although it is signed out.
    @ObservationIgnored var unfinishedErasureScope: JellyfinLibraryScope?

    // MARK: Persistence (see `LibraryStore+Recovery.swift`)

    /// `true` when the launch load could not read the persistent store (or it could not be opened). The library is
    /// then shown empty, persistence is read-only and Jellyfin reconciliation refuses to run, so nothing overwrites
    /// the unread data.
    public internal(set) var persistenceLoadFailed = false
    public internal(set) var persistenceLoadErrorMessage: String?
    public internal(set) var persistenceFailureKind: PersistenceFailureKind?
    /// Why the latest changes could not be saved; `nil` once they are. They stay queued, see
    /// `retryPendingPersistenceWrites()`.
    public internal(set) var persistenceWriteError: String?

    /// Damaged records that this launch's migration of the legacy JSON library had to leave out. The file itself is kept.
    public internal(set) var skippedLegacyRecordCount = 0
    /// Stored books and unsent edits that the last load could not read and left out. They stay in the database.
    public internal(set) var skippedPersistedBookCount = 0
    public internal(set) var skippedPersistedOutboxCount = 0
    /// IDs of the books counted by `skippedPersistedBookCount`. Their rows, unsent edits and downloads stay untouched.
    @ObservationIgnored var skippedPersistedBookIds: Set<String> = []

    @ObservationIgnored var writer: ShioriPersistenceWriter?
    @ObservationIgnored let storeSpec: PersistenceStoreSpec
    @ObservationIgnored private(set) var storeOpenError: (any Error)?
    /// Held while the database is reopened, reset or erased.
    @ObservationIgnored var isRecoveringPersistence = false
    @ObservationIgnored var isErasingLibrary = false
    /// Work that started before an erasure must not add anything after it.
    @ObservationIgnored var erasureGeneration = 0
    /// Imports that are still copying or reading their file.
    @ObservationIgnored var runningImports: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var corruptedStoreBackupsDirectory = LibraryStore.defaultCorruptedStoreBackupsDirectory
    /// Test seam: make moving a database file into the backup fail.
    @ObservationIgnored var moveStoreFile: ((URL, URL) throws -> Void)?
    @ObservationIgnored var sharedCaches: LibrarySharedCaches

    /// Called after a downloaded book was added to the library, or when a download failed. Cancellation is silent.
    @ObservationIgnored public var onDownloadEvent: (@MainActor (BookDownloadEvent) -> Void)?

    @ObservationIgnored let defaults: UserDefaults?
    @ObservationIgnored let legacyStateURL: URL?
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    @ObservationIgnored var optimizationTask: Task<BatchOptimizationSummary, Never>?
    /// Marks the downloads of earlier versions after a load (see `DownloadManager.excludeDownloadsFromBackup(of:)`).
    @ObservationIgnored var backupExclusionTask: Task<Void, Never>?
    /// Reads a login that could not be read before (see `handleAppDidBecomeActive()`).
    @ObservationIgnored private(set) var sessionRestoreTask: Task<Void, Never>?
    /// Last book whose progress changed; a *different* book becoming active re-sorts derived groupings once.
    @ObservationIgnored var lastActiveBookId: String?
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
    /// The return to the foreground was handled; reset when the app enters the background.
    @ObservationIgnored private var didHandleForeground = false
    /// A requested flush that has not begun yet, so it still covers everything that is changed until then.
    @ObservationIgnored private var upcomingFlush: Task<Void, Never>?

    // MARK: Remote outbox (see `LibraryStore+RemoteOutbox.swift`)

    /// Local favorite / progress edits the Jellyfin server has not confirmed yet.
    @ObservationIgnored var pendingRemoteMutations: [PendingRemoteMutationKey: PendingRemoteMutation] = [:]
    /// Highest generation ever used per key; outlives the mutation so a late ack never matches a newer edit.
    @ObservationIgnored var pendingMutationHighWater: [PendingRemoteMutationKey: Int64] = [:]
    /// Writer sequence that must be committed before the mutation may be sent.
    @ObservationIgnored var pendingPersistenceSeq: [PendingRemoteMutationKey: Int64] = [:]
    /// Mutations that may be older than the server's state (restored from disk, or a failed send).
    @ObservationIgnored var requiresRecencyCheckKeys: Set<PendingRemoteMutationKey> = []
    /// Mutations the server refused for good, by key. Not sent again until a newer edit replaces them or the app is
    /// relaunched; they stay in the persisted outbox.
    @ObservationIgnored var rejectedMutations: [PendingRemoteMutationKey: RejectedRemoteMutation] = [:]
    /// Mutations answered with HTTP 404, by generation. A proxy or a restarting server says that too, so only a complete
    /// listing without the item discards them (see `resolveUnverifiedNotFoundMutations`).
    @ObservationIgnored var unverifiedNotFoundGenerations: [PendingRemoteMutationKey: Int64] = [:]
    @ObservationIgnored var mutationSequence: Int64 = 0
    /// `mutationSequence` at the last edit, ack or drop per key (see `ReconciliationFence`).
    @ObservationIgnored var lastTouchedSequence: [PendingRemoteMutationKey: Int64] = [:]
    /// `false` until the persisted outbox was merged; nothing is sent or reconciled before that.
    @ObservationIgnored var hasHydratedOutbox = false
    @ObservationIgnored var progressPushDelayTasks: [PendingRemoteMutationKey: Task<Void, Never>] = [:]
    @ObservationIgnored var lastProgressPushAt: [PendingRemoteMutationKey: Date] = [:]
    @ObservationIgnored var activeOutboxFlush: ActiveOutboxFlush?
    /// Fires at `outboxBackoffDeadline`, the earliest retry in `outboxRetryState`.
    @ObservationIgnored var outboxBackoffTask: Task<Void, Never>?
    @ObservationIgnored var outboxBackoffDeadline: ContinuousClock.Instant?
    @ObservationIgnored var outboxRetryState: [PendingRemoteMutationKey: OutboxRetryEntry] = [:]
    /// Test seam: the waits before each automatic retry of an edit.
    @ObservationIgnored var outboxBackoffDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(45), .seconds(120)]

    /// Finished downloads whose book is being updated right now, by attempt.
    @ObservationIgnored var finalizingDownloads: Set<UUID> = []
    /// Test seam: suspends a load after the stored library was read and prepared, before any of it is published.
    @ObservationIgnored var didPrepareLoadedState: @MainActor () async -> Void = {}
    /// Test seam: gate or replace the metadata extraction after a download.
    @ObservationIgnored var readDownloadedBookInfo: @Sendable (URL) -> DownloadedBookInfo? = {
        DownloadedBookInfo.read(from: $0)
    }

    /// Test seam (H3): gate or replace the compression step of download optimization. It only writes `output`;
    /// the guarded file replacement stays in `LibraryStore`.
    @ObservationIgnored var compressDownloadedBook: DownloadedBookCompressor = LibraryStore.compressWithEPUBCompressor

    /// Test seam: replace the check an optimized copy has to pass before it takes the place of the download.
    @ObservationIgnored var validateOptimizedBook: @Sendable (URL) throws -> ValidatedBookMetadata = {
        try DownloadValidator.validateBookFile(at: $0)
    }

    static let sanitizedVersionKey = "shiori.catalogSanitizedVersion"
    /// Set once the legacy JSON library is known to be in SwiftData, so emptying the library never re-imports it.
    static let legacyMigratedKey = "shiori.legacyStateMigrated"

    /// - Parameters:
    ///   - inMemoryStore: `true` for tests/previews: in-memory SwiftData, no `UserDefaults`, no legacy JSON,
    ///     no launch load (the store starts empty and `isLoaded == true` immediately).
    ///   - container: Existing store to open (restart tests). Always runs the launch load, also with `inMemoryStore`.
    ///   - defaults: Settings and migration-marker backing store (ignored when `inMemoryStore` is `true`).
    ///   - legacyStateURL: Legacy JSON library to migrate once. `nil` = `Documents/shiori_library_state.json`
    ///     (none when `inMemoryStore` is `true`).
    ///   - storeSpec: Database location when no `container` is given. Defaults to the app's store, or an in-memory one
    ///     when `inMemoryStore` is `true`.
    public init(
        jellyfinClient: JellyfinClient,
        downloadManager: DownloadManager,
        inMemoryStore: Bool = false,
        container: ModelContainer? = nil,
        defaults: UserDefaults? = .standard,
        legacyStateURL: URL? = nil,
        storeSpec: PersistenceStoreSpec? = nil,
    ) {
        self.jellyfinClient = jellyfinClient
        self.downloadManager = downloadManager
        let resolvedDefaults = inMemoryStore ? nil : defaults
        self.defaults = resolvedDefaults
        settingsStore = SettingsStore(defaults: resolvedDefaults)
        catalog = CatalogStore()
        readingState = ReadingStateStore()
        readingState.catalog = catalog

        boundSessionEpoch = jellyfinClient.sessionEpoch
        boundScope = jellyfinClient.session.map(JellyfinLibraryScope.init(session:))
        offlineScopePolicy = Self.storedValue(forKey: Self.offlineRetainedScopeKey, in: resolvedDefaults)
        legacyVerifiedOwners = Self.storedValue(forKey: Self.legacyVerifiedOwnersKey, in: resolvedDefaults) ?? [:]
        sharedCaches = inMemoryStore ? .inert : .live

        let spec = container.map(PersistenceStoreSpec.init(container:)) ?? storeSpec ?? (inMemoryStore ? .inMemory : .appDefault)
        self.storeSpec = spec
        do {
            let resolvedContainer = try container ?? ShioriPersistenceSchema.makeContainer(spec: spec)
            dataStore = ShioriSwiftDataStore(container: resolvedContainer)
            writer = ShioriPersistenceWriter(container: resolvedContainer)
        } catch {
            storeOpenError = error
        }

        if inMemoryStore || legacyStateURL != nil {
            self.legacyStateURL = legacyStateURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            self.legacyStateURL = docs?.appendingPathComponent("shiori_library_state.json")
        }
        observeWriteOutcomes()
        observeDownloads()
        jellyfinClient.addSessionChangeObserver { [weak self] in self?.rebindToCurrentSession() }
        if inMemoryStore, container == nil, storeSpec == nil {
            catalog.isLoaded = true
            hasHydratedOutbox = true
        } else {
            loadTask = Task { [weak self] in
                await self?.loadPersistedState()
            }
        }
        if !inMemoryStore {
            observeAppLifecycle()
        }
    }

    deinit {
        loadTask?.cancel()
        optimizationTask?.cancel()
        outboxBackoffTask?.cancel()
        for task in progressPushDelayTasks.values {
            task.cancel()
        }
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private static func storedValue<Value: Decodable>(forKey key: String, in defaults: UserDefaults?) -> Value? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func store(_ value: (some Encodable)?, forKey key: String) {
        guard let defaults else { return }
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Flushes queued writes + Jellyfin progress when backgrounding and re-scans local files on foreground,
    /// independent of view wiring (so the last page turn is never lost to the write-coalescing delay).
    /// Views may still call `flushPendingWritesNow()` and `handleAppDidBecomeActive()` for the same transition: that joins
    /// the flush and does not repeat the re-scan.
    private func observeAppLifecycle() {
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.didHandleForeground = false
                self?.flushForBackground()
            }
        })
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAppDidBecomeActive()
            }
        })
    }

    private func flushForBackground() {
        let app = UIApplication.shared
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = app.beginBackgroundTask(withName: "shiori.flushPendingWrites") {
            if taskId != .invalid {
                app.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }
        let flush = requestFlush()
        Task { @MainActor in
            await flush.value
            if taskId != .invalid {
                app.endBackgroundTask(taskId)
                taskId = .invalid
            }
        }
    }

    // MARK: - Loading

    /// Suspends until the launch load has completed.
    public func waitUntilLoaded() async {
        await loadTask?.value
    }

    // MARK: - Persistence Control

    /// Commits all queued SwiftData writes, then pushes the Jellyfin outbox. Call on reader close / backgrounding.
    /// Failures are kept queued for the next drain and exposed via `persistenceWriteError`; nothing is sent to the
    /// server while local writes cannot be saved.
    public func flushPendingWrites() async {
        if !catalog.isLoaded {
            await waitUntilLoaded()
        }
        guard !persistenceLoadFailed, let writer, !writer.isReadOnly else { return }
        do {
            try await writer.flush()
        } catch {
            return
        }
        await flushPendingRemoteMutations(checkServerRecency: false)
        try? await writer.flush()
    }

    /// Non-blocking variant of `flushPendingWrites()` (hands the pending batch to the background actor now).
    public func flushPendingWritesNow() {
        guard !persistenceLoadFailed, let writer, !writer.isReadOnly else { return }
        writer.drainNow()
        requestFlush()
    }

    /// Runs `flushPendingWrites()` in a task. Requests made before it begins share one.
    @discardableResult
    func requestFlush() -> Task<Void, Never> {
        if let upcomingFlush {
            return upcomingFlush
        }
        let flush = Task { [weak self] in
            self?.upcomingFlush = nil
            await self?.flushPendingWrites()
        }
        upcomingFlush = flush
        return flush
    }

    /// Call when the app returns to the foreground: re-scans local files (async) for size / existence changes and
    /// retries unsent Jellyfin edits. Does nothing when this return was already handled.
    public func handleAppDidBecomeActive() {
        guard !didHandleForeground else { return }
        // Without observers nothing would tell when the app leaves the foreground again.
        didHandleForeground = !lifecycleObservers.isEmpty
        downloadManager.refreshLocalFileIndex()
        resetOutboxBackoff()
        guard jellyfinClient.credentialReadError != nil else {
            flushPendingRemoteMutationsInBackground()
            return
        }
        sessionRestoreTask = Task { [weak self, jellyfinClient] in
            await jellyfinClient.retryRestoringSessionOffMain()
            self?.flushPendingRemoteMutationsInBackground()
        }
    }

    public func saveSettings() {
        settingsStore.save()
    }

    /// Persists settings and (diff-only) every book + shelves.
    public func saveState() {
        settingsStore.save()
        writer?.upsertBooks(catalog.peekAll())
        let shelves = catalog.shelves
        writer?.enqueue { $0.replaceShelves(shelves) }
    }
}
