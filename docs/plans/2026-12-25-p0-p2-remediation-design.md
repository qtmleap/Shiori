# Shiori P0–P2 Remediation Technical Design (Rev. 2 — Post-Review Final)

- **Date**: 2026-12-25
- **Target Repository**: `qtmleap/Shiori` (iOS 17.0+ Universal iPhone/iPad)
- **Source Report**: `docs/reports/2026-12-25-shiori-cross-review-v2.md`
- **Revision Status**: Finalized after Astra design review — resolves all 8 blocking flaws and incorporates all recommended tightenings.
- **Constraints**:
  - Minimum deployment target: **iOS 17.0** (`#available` / `@available` guards for iOS 18+/26+ APIs only).
  - **SwiftLint `--strict`** (hard **400-line** cap per file, 4 golden SwiftUI rules, `sorted_imports`, `empty_count`, `empty_string`, `first_where`, `redundant_nil_coalescing`) and **`swiftformat --lint .`** must remain clean.
  - **Apple HIG & UI rules**: `.confirmationDialog` + `role: .destructive` for all irreversible/destructive actions, transient toast overlays (zero layout-shifting inline banners), no explanatory prose in UI, no Save inside `Form`/`List`, no directly editable `TextField` on Settings screens, no left accent borders, no Box-in-Box nesting, at most one Primary CTA per screen/sheet.
  - **Parallel implementation safety**: `Shiori.xcodeproj` uses `PBXFileSystemSynchronizedRootGroup`, so new `.swift` files under `Shiori/`, `ShioriTests/`, and `Packages/ShioriCore/` require **zero** `project.pbxproj` edits. All file lists are strictly partitioned across **Track A (Core — Opus)**, **Track B (App/UI — Sonnet)**, and **Track C (CI/CD & Docs)** with zero file overlap.

---

## 0. Cross-Track Frozen Public API Contract (Core ↔ App)

Track A (`Packages/ShioriCore/`) and Track B (`Shiori/`) execute against the exact public signatures below:

```swift
// 1. P0-1: Book Deletion Safety (LibraryStore)
extension LibraryStore {
    /// `true` for `.local` and `.sample` books; `false` for `.jellyfin` books (which must not be deleted from the catalog
    /// because reconciliation would silently resurrect them without annotations).
    public static func canRemoveFromLibrary(_ item: MangaItem) -> Bool
    /// Resolves the authoritative stored row first; deletes `.local`/`.sample` books and their annotations.
    /// Returns `false` (no-op) for `.jellyfin` rows or absent books.
    @discardableResult public func removeLocalBook(_ item: MangaItem) -> Bool
    /// Strictly returns the live book from the active catalog (`nil` if absent or belongs to another account).
    /// Never falls back to a stale caller copy.
    public func activeBook(id: String) -> MangaItem?
}

// 2. P1-1: Batch Local Import (LibraryStore+Import)
public struct LocalImportSummary: Sendable, Equatable {
    public let imported: [MangaItem]
    public let firstErrorMessage: String?
}
extension LibraryStore {
    public func importLocalBooks(from securityScopedURLs: [URL]) async -> LocalImportSummary
}

// 3. P1-2 & P2-1: Unified Download Events, Background Session & Actual Quality (DownloadManager / LibraryStore)
public struct DownloadCompletionResult: Sendable, Equatable {
    public let bookId: String
    public let localURL: URL
    public let appliedQuality: DownloadQuality
    public let serverId: String?
    public let userId: String?
}
public enum BookDownloadEvent: Sendable, Equatable {
    case completed(bookId: String, localURL: URL)
    case failed(bookId: String, message: String)
}
extension DownloadManager {
    public static let backgroundSessionIdentifier: String // "jp.qleap.shiori.downloads"
    public static let maxConcurrentDownloads: Int // 3
    public static let maxConcurrentProcessing: Int // 1
    /// Async callback awaited before invoking the background URLSession system completion handler.
    public var onBackgroundDownloadCommitted: (@MainActor (DownloadCompletionResult) async -> Void)? { get set }
    public func registerBackgroundSessionCompletionHandler(identifier: String, completionHandler: @escaping @MainActor () -> Void)
    public func lastCommittedQuality(for bookId: String) -> DownloadQuality
    public func cancelAllDownloads(recordTombstones: Bool = true)
    public func wipeAllDownloadsAndState() async throws
}
extension LibraryStore {
    /// Emitted after `finalizeDownloadedBook` finishes (or download/finalization fails), enabling unified auto-open + error toast.
    public var onDownloadEvent: (@MainActor (BookDownloadEvent) -> Void)? { get set }
}

// 4. P1-3 & P1-5: Multi-Account Isolation, Persistence Recovery & Emergency Reset
public enum PersistenceFailureKind: Sendable, Equatable {
    case migrationError
    case unreadableStore
}
extension JellyfinClient {
    /// Synchronous `@MainActor` hook invoked immediately inside `saveSession` and `signOut` transitions.
    /// Does NOT rely on SwiftUI `.onChange` or `@ObservationIgnored` properties.
    @discardableResult
    public func addSessionChangeObserver(_ observer: @escaping @MainActor () -> Void) -> UUID
    public func removeSessionChangeObserver(_ id: UUID)
}
extension JellyfinLibraryScope {
    /// Deterministic, filesystem-safe canonical book ID (`"jf-<16hex>-<safeItemId>"` or `"jf-<16hex>-<16hexItemHash>"`).
    /// Never contains path separators, `..`, or unsafe characters.
    public func canonicalBookId(forItemId itemId: String) -> String
}
extension LibraryStore {
    public internal(set) var persistenceLoadErrorMessage: String? { get }
    public internal(set) var persistenceFailureKind: PersistenceFailureKind? { get }
    /// `true` only when corruption reset is safe to offer (strictly `false` for `.migrationError`).
    public var canOfferStoreReset: Bool { get }
    /// Incremented synchronously on every session rebind / sign-out / emergency reset so UI dismisses stale readers.
    public internal(set) var activeSessionRevision: Int { get }
    public func retryLoadPersistedState() async -> Bool
    public func resetCorruptedPersistentStore() async throws
    public func rebindToCurrentSession()
    public func signOutAndClearRemoteAccountData() async throws
    public func signOutKeepingDownloads()
    /// Comprehensive, fail-closed wipe of ALL accounts, local private books, legacy JSON, EPUB meta/text caches,
    /// covers, credentials, and transfers. Throws on failure — caller MUST NOT disable lock if this throws.
    public func performEmergencyLockReset() async throws
}

// 5. P1-4: Token-Free Cover URLs & Header-Authenticated Requests (JellyfinClient / CoverImageCache)
extension JellyfinClient {
    /// Never includes `api_key` in query string.
    public func coverImageURL(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URL?
    /// Builds a `URLRequest` for `coverImageURL` with `Authorization` and `X-Emby-Token` headers.
    public func coverImageURLRequest(itemId: String, tag: String? = nil, maxWidth: Int = 500) -> URLRequest?
}
extension CoverImageCache {
    public func loadCover(
        bookId: String,
        imageTag: String?,
        localFileURL: URL?,
        remoteRequest: URLRequest?,
    ) async -> UIImage?
    /// Clears in-memory cover caches while preserving the disk cache.
    public func clearMemoryCache()
    /// Cancels in-flight loads, recreates the underlying `ImagePipeline` (dropping any old URLSession/connections),
    /// and clears memory + disk caches on session/account transitions.
    public func resetForSessionChange()
}

// 6. P1-5: Fail-Closed App Lock (AppLockManager)
extension AppLockManager {
    public private(set) var authUnavailableReason: String? { get }
    public var isAuthUnavailable: Bool { authUnavailableReason != nil }
    /// Only invoked after `try await LibraryStore.performEmergencyLockReset()` succeeds without throwing.
    public func disableLockAfterDataWipe()
}

// 7. P1-8: Ruby Annotations (EPUBModels)
public struct EPUBRubyAnnotation: Codable, Hashable, Sendable {
    public let location: Int
    public let length: Int
    public let reading: String
    public init(location: Int, length: Int, reading: String)
}
public enum EPUBPageContent: Hashable, Sendable {
    case image(archivePath: String)
    case text(title: String?, body: String, rubyAnnotations: [EPUBRubyAnnotation] = [])
}

// 8. P1-9: Bookmark Precision (Bookmark / ReadingStateStore / LibraryStore)
// ShioriBookmark gains `public var chapterProgress: Double?` (default `nil`).
extension ReadingStateStore {
    /// Exact predicate-based lookup on `pageIndex` (used with `TextChapterLayout.pageIndex(forProgress:) == displayedSubPage`
    /// in paged text mode, avoiding floating-point tolerance overlap).
    public func bookmark(
        forBookId bookId: String,
        pageIndex: Int,
        where predicate: (ShioriBookmark) -> Bool,
    ) -> ShioriBookmark?
}
extension LibraryStore {
    public func upsertBookmark(
        existingId: String? = nil,
        book: MangaItem,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String?,
        chapterProgress: Double? = nil,
        note: String,
        ribbonColor: BookmarkRibbonColor,
    )
}

// 9. P2-3 & P2-4: Progress Percent Formatting & Next-Volume Navigation
extension ReadingProgressMath {
    public static func displayPercent(progress: Double, isCompleted: Bool) -> Int
}
extension CatalogStore {
    public func nextVolume(after book: MangaItem) -> MangaItem?
}
```

---

## 1. P0-1 — Confirmed Book Deletion & Annotation Safety

### 1.1 Problem & Root Cause
1. `BookDetailSheet.swift:165-177` and `BookBadgesAndMenus.swift:203-207` invoke `libraryStore.deleteBook(liveBook)` with zero confirmation.
2. `LibraryStore.removeBooks(_:)` permanently deletes `CachedBookEntity`, all `CachedBookmarkEntity` rows, all `CachedReadingHistoryEntity` rows, and all `PendingRemoteMutationEntity` rows.
3. For `.jellyfin` books, the server remains authoritative: the next `reconcileJellyfinLibrary()` sees the item missing locally, inserts a brand-new `.new` row, and **silently resurrects the book with all bookmarks, history, shelves, and per-book reader overrides destroyed**.
4. In `DownloadsView.swift:48`, swipe-deleting a `.local` book calls `deleteDownloadedFile`, removing the file on disk while leaving a broken `.local` catalog entry behind.

### 1.2 Semantics & Safety Invariants
Define two strictly disjoint user-facing actions determined by `(resolvedBook.source, downloadState.isDownloaded)`:

| Book Source | Local File Present | Allowed UI Action | Store Call | Annotations / Progress / Shelves | Confirmation Required |
|---|---|---|---|---|---|
| `.jellyfin` | `true` | **ダウンロードファイルを削除** (`trash`) | `deleteDownloadedFile(for:)` | **100% Preserved** (`localFileName = nil`, `optimizedQuality = nil`) | Yes (`.confirmationDialog`, `role: .destructive`) |
| `.jellyfin` | `false` | *(No delete action; remote catalog is managed by Jellyfin)* | — | Untouched | N/A |
| `.local` / `.sample` | any | **本棚から削除** (`trash.fill`) | `removeLocalBook(_:)` | Deleted together with local file | Yes (`.confirmationDialog`, `role: .destructive`) |

**Invariants**:
- **I1 (Resolve stored row first & reject mismatched sources)**:
  - `LibraryStore.removeLocalBook(_ item:)` resolves the authoritative stored row from `catalog.peek(id: item.id)` (never trusting a stale/spoofed caller struct). If absent, or if `Self.canRemoveFromLibrary(resolved) == false` (i.e. `.jellyfin`), return `false` immediately without touching files, catalog, annotations, or outbox.
  - `LibraryStore.deleteDownloadedFile(for item:)` resolves the authoritative stored row (`catalog.peek(id: item.id) ?? hiddenRemoteBooks[item.id]`). Rejects `.local`/`.sample` rows (no-op; `.local`/`.sample` removal MUST go through `removeLocalBook(_:)` so broken local rows are never left behind). For `.jellyfin`, evicts the file on disk and clears `localFileName = nil` + `optimizedQuality = nil` while preserving 100% of bookmarks, history, shelves, reading progress, and `PendingRemoteMutationEntity` rows.
- **I2 (Clean all indexes during account wipe / `removeBooks`)**:
  - `LibraryStore.removeBooks(_:)` removes target IDs from `catalog`, `hiddenRemoteBooks`, `inactiveAccountRemoteBooks`, `ambiguousLegacyRemoteBooks`, `readingState`, `allPersistedBookmarks`, `allPersistedHistory`, and outbox, and deletes corresponding SwiftData rows + downloaded files.
- **I3 (Confirmation outside `.contextMenu`)**: SwiftUI discards `.confirmationDialog` attached inside `.contextMenu`. Both `deleteDownloadedFileConfirmation` and `deleteBookConfirmation` are attached as view modifiers on `BookContextMenuModifier` (alongside `.markAsUnreadConfirmation`) and on `BookDetailSheet` / `DownloadsView`.
- **I4 (Empty section hiding)**: In `BookDetailSheet`, the `"管理"` section is rendered only when at least one destructive management action applies (never an empty section for cloud-only `.jellyfin` books).
- **I5 (Custom shelf deletion confirmation)**: `BookshelfView+Sections.swift` custom shelf context menu `"本棚を削除"` is gated behind `.confirmationDialog` + `role: .destructive`.
- **I6 (Test alignment)**: Update `RemoteOutboxReconciliationTests.swift:188` (`testDeletingABookDiscardsItsUnsentEdits`) to call `removeBooks([book])` (explicit wipe/test removal API) and add a dedicated test asserting `removeLocalBook` rejects `.jellyfin` rows and preserves their pending outbox mutations.

### 1.3 Files
- **Core**: `Packages/ShioriCore/Sources/ShioriCore/Services/LibraryStore+Downloads.swift`, `Packages/ShioriCore/Tests/ShioriCoreTests/RemoteOutboxReconciliationTests.swift`
- **App**: `Shiori/Views/Bookshelf/BookDetailSheet.swift`, `Shiori/Views/Bookshelf/BookBadgesAndMenus.swift`, `Shiori/Views/Library/DownloadsView.swift`, `Shiori/Views/Bookshelf/BookshelfView+Sections.swift`

---

## 2. P0-2 — CI/CD Nonzero-Test Guard & Workflow Audit

### 2.1 Changes
1. **`.github/workflows/integration.yaml`**:
   - In `Build & Test on iOS Simulator`, immediately after `xcodebuild test ... | tee build.log`, add the nonzero-test guard mirroring `ShioriCoreTests`:
     ```bash
     if ! grep -Eq 'Executed [1-9][0-9]* tests?' build.log; then
       echo "::error::ShioriTests executed 0 tests"
       exit 1
     fi
     ```
   - Verify all `uses:` action versions remain aligned with baseline (`actions/checkout@v7`, `actions/cache@v6`, `actions/upload-artifact@v7`, `oven-sh/setup-bun@v2`, `actions/create-github-app-token@acaece7d8da19e4b5d04e168913c70a76932682e # v3.5.0`).
2. **`.github/workflows/deployment.yaml` & `fastlane/Fastfile`**:
   - **Gap 1 (`Fastfile:100`)**: `next_build_number(api_key)` prefers `ENV["MARKETING_VERSION"].to_s.strip` when non-empty before falling back to `get_version_number(xcodeproj: XCODEPROJ, target: SCHEME)`.
   - **Gap 2 (`deployment.yaml`)**: Add `verify` to `workflow_dispatch.inputs.lane.options` and handle `verify)` in `Validate secrets (fail fast)` (requiring `MATCH_PASSWORD`, `MATCH_AUTH`, and `SPM_TOKEN` when `QuantumLeap` is referenced) so archive + signing can be verified remotely without uploading to TestFlight.

---

## 3. P1-1 — Local File Import UI & Onboarding Dead-End

### 3.1 Architecture & UTTypes
1. **Supported Types (`Shiori/Info.plist` + `LocalBookImportTypes`)**:
   - Declare `UTImportedTypeDeclarations` in `Shiori/Info.plist` for `.cbz` (`public.cbz`, conforming to `public.zip-archive` and `public.data`, extension `cbz`) so iOS Files picker reliably enables `.cbz` archives instead of greying them out.
   - Define `LocalBookImportTypes.allowedContentTypes: [UTType]` = `[.epub, UTType(filenameExtension: "cbz") ?? .zip, .zip]` (deduplicated).
2. **Core Import Hardening (`LibraryStore+Import.swift`)**:
   - Keep `importLocalEPUB(from:)` and add `importLocalBooks(from urls: [URL]) async -> LocalImportSummary`:
     - Processes selected URLs sequentially so multiple files can be imported cleanly without flooding disk I/O.
     - Validates `doc.pageCount > 0` and deletes any unreadable temp/copied file from `booksDirectory`.
     - Returns imported `MangaItem`s and the first error message if any file fails, so the UI shows one concise toast.
3. **UI Entry Points**:
   - **`BookshelfView+Toolbar.swift`**: Add `Button { showingFileImporter = true } label: { Label("ファイルをインポート", systemImage: "doc.badge.plus") }` at the top of the `+` toolbar menu.
   - **`BookshelfView+Sections.swift` (`emptyShelfView`)**:
     - Keep at most ONE `.borderedProminent` Primary CTA (`"Jellyfin に接続"` when disconnected, `"Jellyfin と同期"` when connected and `catalog.isEmpty`).
     - Always display a secondary `.bordered` button: `Label("ファイルをインポート", systemImage: "doc.badge.plus")` so users who tap `"あとで"` in `ServerConnectionView` onboarding immediately have a working local import path.
   - **`BookshelfView.swift`**: Attach `.fileImporter(isPresented: $showingFileImporter, allowedContentTypes: LocalBookImportTypes.allowedContentTypes, allowsMultipleSelection: true)` and route results to `libraryStore.importLocalBooks(from:)` + `toastCenter.show(...)`.

---

## 4. P1-2 — Unified Remote Book Opening, Download Progress, Error Toast & Background Transfers

### 4.1 Unified Toast & Book Opening Coordinator
1. **`AppToastCenter` (`Shiori/Views/Theme/AppToast.swift`)**:
   - `@Observable @MainActor final class AppToastCenter` owned by `RootView`, injected via `.environment(toastCenter)`.
   - Single `.overlay(alignment: .bottom)` above `TabView` (above tab bar, `allowsHitTesting(false)`, zero layout shift; replaces `SettingsView`'s local toast).
2. **Unified `RootView.openBook(_ book: MangaItem, page: Int? = nil, chapterProgress: Double? = nil)`**:
   - Eliminates duplicated `handleBookTap` / `handleTap` across `BookshelfView`, `CategoryBooksGridView`, `SeriesDetailView`, `SeriesHeaderCard`, `AuthorWorksView`, `DiscoverView`, `DiscoverSeriesGridView`, `TitlesDirectoryView`, `BookmarksHistoryView`, `DownloadsView`, and `BookDetailSheet`.
   - **Exact state transitions**:
     1. Strictly resolve `guard let live = libraryStore.activeBook(id: book.id)` (rejects books absent from the active catalog — never opens a stale copy from a previous account or deleted item!).
     2. If `downloadManager.isDownloaded(live)` and `localURL` exists on disk → present `ReaderView` immediately (`ReaderLaunchRequest(book: live, initialPage: page, initialChapterProgress: chapterProgress, sourceID: sourceID)`).
     3. Else if `live.source == .jellyfin`:
        - If `!jellyfinClient.isConnected`: `toastCenter.show(String(localized: "Jellyfin サーバーに接続していません"), isError: true)` and return.
        - Store `pendingOpen = PendingBookOpen(bookId: live.id, page: page, chapterProgress: chapterProgress, sourceID: sourceID)` (latest tap wins).
        - If already downloading or queued: show brief non-error toast `"ダウンロード中…"` (progress ring already animates on the cover).
        - Else call `libraryStore.downloadBook(live)`.
     4. Else (`.local`/`.sample` with missing file on disk): `toastCenter.show(String(localized: "書籍ファイルが見つかりませんでした"), isError: true)`.
   - **`LibraryStore.onDownloadEvent` wiring in `RootView`**:
     - `.completed(bookId, _)`: if `pendingOpen?.bookId == bookId && readerLaunch == nil`, resolve `libraryStore.activeBook(id: bookId)`, clear `pendingOpen`, and open `ReaderView` at `(pendingOpen.page, pendingOpen.chapterProgress)`.
     - `.failed(bookId, message)`: clear `pendingOpen` if matching, and call `toastCenter.show(message, isError: true)`.
   - **`BookDetailSheet.swift`**: When `download.state` is `.downloading(let fraction)`, display an inline `ProgressView(value: fraction)` + `"キャンセル"` button calling `downloadManager.cancelDownload(bookId: liveBook.id)`.

### 4.2 Background `URLSession` Transfer, Durable Attempt Ledger & Cold-Relaunch Recovery (`DownloadManager`)
1. **Session Configuration & Origin Policy**:
   - When `sessionConfiguration == nil` (production), create `URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)` (`"jp.qleap.shiori.downloads"`):
     - `isDiscretionary = false`
     - `sessionSendsLaunchEvents = true`
     - `waitsForConnectivity = true`
     - `httpMaximumConnectionsPerHost = Self.maxConcurrentDownloads`
   - Unit tests / test host pass an ephemeral or mock `URLSessionConfiguration` (avoiding global background-session identifier conflicts).
   - **Background Redirect Security Policy**: Because iOS background `URLSession` cannot intercept HTTP redirects via `willPerformHTTPRedirection`, authenticated Jellyfin download endpoints require same-origin URLs (no untrusted third-party redirects). In `StagedDownload.stage(_:response:requestURL:)`, verify that `response?.url` (when HTTP/HTTPS) matches the original `requestURL`'s origin (`scheme`, `host`, effective `port`), rejecting cross-origin redirected payloads before staging!
2. **Durable Scoped Attempt Ledger + Cancellation Tombstones (`DownloadTransferLedger.swift`, NEW)**:
   - Never rely on `task.taskDescription` alone to reconstruct state on cold launch — doing so can resurrect cancelled or deleted transfers!
   - Persist a lightweight atomic JSON file (`Application Support/Shiori/download-ledger.json`; disabled or injected URL in tests) containing:
     - `activeAttempts: [String: PersistedDownloadAttempt]` keyed by `bookId` (`{ bookId, token: UUID, serverId: String?, userId: String?, quality: DownloadQuality, createdAt: Date }`).
     - `cancelledTokens: [UUID: Date]` (tombstones pruned after 7 days), written synchronously whenever `cancelDownload`, `deleteDownloadedFile`, `cancelAllDownloads`, or `wipeAllDownloadsAndState` cancels an attempt.
   - `task.taskDescription` stores the JSON-encoded `BackgroundTaskMetadata(bookId, token, serverId, userId, qualityRaw)` solely to identify which ledger entry an OS `URLSessionDownloadTask` corresponds to.
3. **Cold-Launch Reconciliation Barrier (Before Admitting New Work)**:
   - On background-session initialization, run `reconcileSurvivingBackgroundTasks()` via `downloadSession.getTasksWithCompletionHandler` before admitting new `startDownload` calls (queued until reconciliation finishes):
     - For each surviving `URLSessionDownloadTask`: decode `taskDescription`.
     - If decoding fails, `ledger.isCancelled(token)`, OR `ledger.activeAttempts[bookId]?.token != token`: **cancel the OS task immediately** and ignore it (prevents resurrection of cancelled/superseded downloads!).
     - Otherwise re-attach into `activeTasks`, `taskToAttempt`, `activeTransferTokens`, `downloadQualityById`, and `BookDownloadProgress`.
   - In `handleFinished` / `handleFailure` (even during cold launch before `getTasksWithCompletionHandler` resolves): accept a callback **ONLY** when `ledger.isCurrentAttempt(bookId: attempt.bookId, token: attempt.token)` is `true` and `!ledger.isCancelled(attempt.token)`. Otherwise discard any staged file and drop the callback!
4. **Serialized Delegate Delivery**:
   - Create `downloadSession` with a dedicated serial `OperationQueue` (`maxConcurrentOperationCount = 1`, `qualityOfService = .utility`) as `delegateQueue`, and deliver delegate events to `@MainActor` via a single FIFO `AsyncStream<DownloadDelegateEvent>` consumer task (replacing ad-hoc `Task { @MainActor in ... }` hops). This guarantees strict ordering across `didWriteData` → `didFinishDownloadingTo` → `didCompleteWithError` → `urlSessionDidFinishEvents`.
5. **AppDelegate & System Completion Handler Durability Barrier**:
   - Add `ShioriAppDelegate: NSObject, UIApplicationDelegate` via `@UIApplicationDelegateAdaptor` in `ShioriApp.swift`.
   - `application(_:handleEventsForBackgroundURLSession:completionHandler:)` forwards to the live `DownloadManager` via `BackgroundDownloadRegistry`.
   - In `DownloadManager+SessionDelegate.swift`:
     - `onBackgroundDownloadCommitted` is `async` (`@MainActor (DownloadCompletionResult) async -> Void`). `LibraryStore` wires it to await `waitUntilLoaded()`, run `finalizeDownloadedBook(...)`, and await `try? await writer?.flush()` (durable commit!).
     - Track `pendingBackgroundFinalizations: Int` around `await onBackgroundDownloadCommitted(result)`.
     - `urlSessionDidFinishEvents(forBackgroundURLSession:)` sets `didFinishBackgroundEvents = true` and invokes the stored system `completionHandler` **exactly once** on `@MainActor` ONLY after all queued delegate events have drained, `activeCompressionTasks.isEmpty`, `processingQueue.isEmpty`, AND `pendingBackgroundFinalizations == 0`.

---

## 5. P1-3 — Multi-Account Isolation & `persistenceLoadFailed` Recovery

### 5.1 Root Cause of Cross-Account Collisions & Leakage
1. `LibrarySyncPlanner+Reconciliation.swift:14` hardcodes `bookId = "jf-\(jfItem.id)"`, causing Account B on the same server to collide with Account A's row and drop its entire library.
2. `JellyfinReconciliationModels.swift:49-65` allows `accountMatches` to return `true` when `book.jellyfinUserId == nil`, allowing Account B to adopt Account A's unstamped legacy rows by URL match alone.
3. `JellyfinClient.sessionEpoch` is `@ObservationIgnored`, so SwiftUI `.onChange` cannot guarantee timely session rebinding.
4. `LibraryStore+RemoteOutboxFlush.swift:234-237` drops (deletes) any outbox mutation absent from `catalog` and `hiddenRemoteBooks`, which would wipe inactive-account outbox rows.
5. `LibraryStore+Import.swift:6-15` scopes cached Jellyfin folder listings by `serverId` alone instead of `(serverId, userId)`.
6. `JellyfinClient+Authentication.swift:79, 108` falls back to `UUID().uuidString` when `serverId` is absent, which would orphan a user's books on re-login.

### 5.2 Scoped, Filesystem-Safe Canonical Book IDs & Deterministic Server IDs
1. **Deterministic Server ID Fallback (`JellyfinClient+Authentication.swift:79, 108`)**:
   - Replace `auth.serverId ?? serverInfo.id ?? UUID().uuidString` with `JellyfinClient.resolvedServerId(authServerId: auth.serverId, publicInfoId: serverInfo.id, serverURL: serverURL)`:
     - Prefer non-empty trimmed `auth.serverId`, then non-empty trimmed `serverInfo.id`, then deterministic `"url-\(sha256Prefix16(JellyfinLibraryScope.normalizedURL(serverURL)))"` — never a random `UUID()`.
2. **Filesystem-Safe Canonical Book ID (`JellyfinReconciliationModels.swift`)**:
   ```swift
   extension JellyfinLibraryScope {
       /// Deterministic, filesystem-safe canonical book ID. Rejects path separators, `..`, NUL, and overly long IDs.
       public func canonicalBookId(forItemId itemId: String) -> String {
           let safeItem = Self.filesystemSafeItemToken(itemId)
           guard let sid = stableServerId, let uid = stableUserId else {
               return "jf-\(safeItem)"
           }
           let digest = SHA256.hash(data: Data("\(sid)\u{1F}\(uid)".utf8))
           let tag = digest.prefix(8).map { String(format: "%02x", $0) }.joined() // 16 hex chars
           return "jf-\(tag)-\(safeItem)"
       }

       /// Allows ASCII `[A-Za-z0-9_-]` of length 1...64 (excluding `.` / `..`); hashes anything else to 16 hex chars.
       static func filesystemSafeItemToken(_ raw: String) -> String { ... }
   }
   ```
   - Guarantees `"\(bookId).epub"` can never escape `booksDirectory` via path traversal or invalid filename characters.

### 5.3 Verified Ownership, Ambiguous Legacy Preservation & Reserved Inactive IDs
1. **Verified Legacy Ownership (`JellyfinReconciliationModels.swift`, `LibraryStore+AccountIsolation.swift`)**:
   - **Stamped rows** (`jellyfinServerId != nil && jellyfinUserId != nil`): owned iff `jellyfinServerId == stableServerId && jellyfinUserId == stableUserId`.
   - **Unstamped / partial legacy rows** (`jellyfinUserId == nil` or `jellyfinServerId == nil`): automatic adoption by `scope` is permitted **ONLY** when ownership is verified (`verifiedLegacyOwner: JellyfinLibraryScope?` passed into `owns(_:verifiedLegacyOwner:)` / `mayAdopt(_:verifiedLegacyOwner:)`):
     - Specifically: `urlMatches(book)` AND `(book.jellyfinServerId == nil || book.jellyfinServerId == stableServerId)` AND **either**:
       - `defaults` already records `legacyVerifiedOwner[normalizedURL] == (stableServerId, stableUserId)`, **OR**
       - The persisted store contains **zero** stamped rows belonging to any other `userId` for that server/URL (true single-account legacy upgrade) — upon first bind, record `legacyVerifiedOwner[normalizedURL] = (stableServerId, stableUserId)` durably in `defaults`!
     - Any unstamped/partial row that fails verified ownership is placed into **`ambiguousLegacyRemoteBooks: [String: MangaItem]`** — preserved untouched in SwiftData, excluded from active `catalog`, never overwritten/adopted by another account, and never deleted by outbox flush.
2. **Reserve Inactive & Ambiguous IDs During Reconciliation (`LibrarySyncPlanner+Reconciliation.swift`, `LibraryStore+JellyfinSync.swift`)**:
   - Pass `reservedIds: Set<String> = Set(inactiveAccountRemoteBooks.keys).union(ambiguousLegacyRemoteBooks.keys)` into `LibrarySyncPlanner.reconcile(active:hidden:reservedIds:remote:scope:verifiedLegacyOwner:)`.
   - Resolution order:
     1. `active.byId[patch.bookId]` → adopt if `scope.mayAdopt(row, ...)`, else `.collision`.
     2. `hidden.byId[patch.bookId]` → restore if `scope.mayAdopt(row, ...)`, else `.collision`.
     3. If `reservedIds.contains(patch.bookId)` → `.collision` (prevents SwiftData upsert from overwriting another account's row by ID!).
     4. `active.firstAdoptable(jellyfinItemId: patch.jellyfinItemId, ...)` → in-place adoption of verified legacy `"jf-<itemId>"` rows owned by `scope` (100% preserving local files, bookmarks, history, shelves, outbox!).
     5. `hidden.firstAdoptable(...)` → restores verified legacy hidden rows.
     6. `.new` with `id = patch.bookId` (`"jf-<tag>-<safeItemId>"`).
   - In `applyAdditions`, also re-check `!inactiveAccountRemoteBooks.keys.contains(id) && !ambiguousLegacyRemoteBooks.keys.contains(id)` synchronously on `@MainActor`.

### 5.4 Synchronous Session Rebinding, Outbox Protection & Signed-Out Isolation
1. **4-Way In-Memory Book Partition (`LibraryStore+AccountIsolation.swift`)**:
   - `catalog`: Visible active books (always includes `.local` and `.sample`).
     - When **signed in** (`session != nil`): includes ONLY `.jellyfin` rows owned by `JellyfinLibraryScope(session: session)` (using verified legacy ownership) with `remoteMissingSince == nil`.
     - When **signed out** (`session == nil`):
       - Persist explicit `offlineRetainedScope` (`enum OfflineScopePolicy: Codable { case none; case scope(JellyfinLibraryScope) }`) in `defaults`.
       - When `.scope(retained)`: expose ONLY `.jellyfin` rows owned by `retained` with `remoteMissingSince == nil`.
       - When `.none`: expose **ZERO** `.jellyfin` rows (only `.local` + `.sample`).
       - Unset (`defaults == nil` in headless tests, or pre-remediation single-account install before first sign-out): expose remote rows ONLY if all `.jellyfin` rows in the store belong to at most **one** unambiguous `(serverId, userId)` scope; if 2+ distinct accounts exist while signed out with no explicit `offlineRetainedScope`, fail closed and expose **zero** `.jellyfin` rows!
   - `hiddenRemoteBooks`: `.jellyfin` rows owned by the active (or retained offline) scope with `remoteMissingSince != nil`.
   - `inactiveAccountRemoteBooks`: `.jellyfin` rows belonging to **other** `(serverId, userId)` accounts. Untouched in SwiftData, excluded from `catalog` and active reconciliation.
   - `ambiguousLegacyRemoteBooks`: unstamped/partial `.jellyfin` rows without verified ownership. Preserved untouched in SwiftData.
2. **Synchronous Session Rebinding (NO `.onChange` on `@ObservationIgnored`)**:
   - `JellyfinClient` exposes `addSessionChangeObserver(_:)` invoked synchronously inside `saveSession(...)` and `signOut()`.
   - `LibraryStore.init` registers `{ [weak self] in self?.rebindToCurrentSession() }`, and tracks `boundSessionEpoch: Int64` + `boundScope: JellyfinLibraryScope?`.
   - `rebindToCurrentSession()` runs synchronously on `@MainActor`:
     1. Updates `boundSessionEpoch = jellyfinClient.sessionEpoch` and `boundScope`.
     2. If signed in, clears `offlineRetainedScope = .none`.
     3. Cancels in-flight Jellyfin downloads belonging to the previous session (`downloadManager.cancelDownloads(notMatchingScope: boundScope)`).
     4. Calls `CoverImageCache.shared.resetForSessionChange()`.
     5. Repartitions all books across `catalog` / `hiddenRemoteBooks` / `inactiveAccountRemoteBooks` / `ambiguousLegacyRemoteBooks`, replacing `catalog` **synchronously** (`catalog.replaceAll(visible, rebuildSynchronously: true)`) so stale-while-revalidate never flashes Account A's `allSeriesGroups` / `Discover` to Account B!
     6. Filters `allPersistedBookmarks` and `allPersistedHistory` by active `visibleBookIds` **BEFORE** applying `ReadingStateStore.historyLimit` (`ReadingStateStore.swift:179`), then loads `readingState` so Account A's history never truncates or leaks into Account B!
     7. Increments `activeSessionRevision += 1` so `RootView` immediately dismisses any open `ReaderView` whose book is no longer in `catalog.book(id:)` and clears `pendingOpen`.
3. **Launch Hydration Repartitioning BEFORE Publishing (`LibraryStore+Loading.swift`)**:
   - In `loadPersistedState()`, merge persisted rows + preexisting rows + outbox, then partition for the current `jellyfinClient` session / `offlineRetainedScope` **before** calling `catalog.replaceAll(...)` and `readingState.load(...)`. Never publish cross-account rows even for a single frame!
4. **Sync & Outbox Gating (`LibraryStore+JellyfinSync.swift`, `LibraryStore+RemoteOutboxFlush.swift`)**:
   - Both `reconcileJellyfinLibrary()` and `flushPendingRemoteMutations()` assert `boundSessionEpoch == jellyfinClient.sessionEpoch` (calling `rebindToCurrentSession()` synchronously if needed) and verify `key == currentJellyfinSyncKey()` across every suspension point.
   - In `LibraryStore+RemoteOutboxFlush.swift:234-237` (`obstacle(to:sessionKey:)`):
     ```swift
     guard let book = catalog.peek(id: mutation.key.bookId) else {
         if hiddenRemoteBooks[mutation.key.bookId] != nil
             || inactiveAccountRemoteBooks[mutation.key.bookId] != nil
             || ambiguousLegacyRemoteBooks[mutation.key.bookId] != nil
         {
             return .skipped
         }
         removePendingMutation(mutation)
         return .dropped
     }
     ```
     Inactive-account and ambiguous-legacy outbox mutations are **skipped, NEVER deleted**!
5. **Per-Account Folder Cache Scoping (`LibraryStore+Import.swift`, `ShioriSwiftDataStore.swift`, `ShioriPersistenceActor.swift`)**:
   - Scope `CachedJellyfinFolderEntity` reads/writes by `folderScopeKey = "\(session.serverId)\u{1F}\(session.userId)"` (requiring both non-empty `serverId` and `userId`; returns `[]` / no-op when signed out). Stored in `CachedJellyfinFolderEntity.serverId` so zero schema change is required while guaranteeing strict `(serverId, userId)` isolation.
6. **Sign-Out Flows (`SettingsView.swift`)**:
   - `.confirmationDialog("ログアウトしますか？")` offers two explicit choices:
     1. `"ログアウトしてリモート蔵書を削除"` (`role: .destructive`) → `try await libraryStore.signOutAndClearRemoteAccountData()` (sets `offlineRetainedScope = .none`, deletes active account's Jellyfin rows from all indexes, downloaded files, bookmarks, history, outbox mutations, scoped `CachedJellyfinFolderEntity`, flushes SwiftData, clears cover cache, signs out).
     2. `"ログアウト（ダウンロード済みを残す）"` → `libraryStore.signOutKeepingDownloads()` (persists `offlineRetainedScope = .scope(activeScope)`, signs out, clears memory cover cache).

### 5.5 Serialized Persistence Recovery Barrier & Visible `persistenceLoadFailed` UI
1. **Replaceable Container/Writer Behind Serialized Barrier (`LibraryStore`, `ShioriPersistenceWriter`, `ShioriPersistenceSchema`)**:
   - Introduce `PersistenceStoreSpec` (`.defaultStore(url: URL)`, `.customURL(URL)`, `.inMemory`) resolved once at `LibraryStore.init` (so `ShioriPersistenceSchema.makeContainer(spec:)` is the single factory used by `ShioriPersistenceSchema.swift`, `ShioriSwiftDataStore.swift`, and recovery/reset).
   - Make `dataStore: ShioriSwiftDataStore?` (`public internal(set) var`) and `writer: ShioriPersistenceWriter?` (`internal var`) replaceable!
   - Add `ShioriPersistenceWriter.quiesceAndShutdown() async`: sets `isReadOnly = true`, cancels `debounceTask`, awaits any in-flight `tail` drain AND awaits `actorTask` completion so every `ModelContext` operation finishes cleanly before releasing the container.
   - Classify load/open errors into `persistenceFailureKind: PersistenceFailureKind?`:
     - `.migrationError`: CoreData/SwiftData migration/model-version errors (`NSCocoaErrorDomain` codes `134100...134599`, or underlying migration error). **`canOfferStoreReset` is strictly `false`!** Never offer automatic corruption reset for migration errors.
     - `.unreadableStore`: genuine SQLite open/corruption/I/O errors (`canOfferStoreReset == true`).
2. **`retryLoadPersistedState() async -> Bool`**:
   - Runs inside the serialized recovery barrier (`guard !isRecoveringPersistence`).
   - If `writer == nil`, attempts to open the container via `ShioriPersistenceSchema.makeContainer(spec: storeSpec)` and install `dataStore` + `writer`.
   - Runs `loadSnapshot()`. On success: clears `persistenceLoadFailed = false`, `persistenceLoadErrorMessage = nil`, `persistenceFailureKind = nil`, sets `writer.isReadOnly = false`, repartitions and hydrates state, returns `true`.
3. **`resetCorruptedPersistentStore() async throws`**:
   - Guarded by `guard persistenceFailureKind == .unreadableStore` (refuses to run on `.migrationError`).
   - Runs inside the serialized recovery barrier:
     1. Cancels `loadTask`, `optimizationTask`, `outboxBackoffTask`, `progressPushDelayTasks`, `catalog.revalidateTask`, and active downloads.
     2. Calls `await writer?.quiesceAndShutdown()`.
     3. Releases all strong references: `writer = nil`, `dataStore = nil` (closing all SQLite file descriptors cleanly before touching files on disk!).
     4. Moves `storeURL`, `storeURL + "-wal"`, and `storeURL + "-shm"` **as one coordinated unit** into **durable, protected storage** under `Application Support/Shiori/CorruptedStoreBackups/<ISO8601>-<UUID>/` (NOT `Caches/`, with `FileProtectionType.completeUntilFirstUserAuthentication` and `isExcludedFromBackup = true`). If any sibling move fails, rolls back already-moved files and throws!
     5. Reopens a fresh `ModelContainer` via `ShioriPersistenceSchema.makeContainer(spec: storeSpec)` and installs fresh `dataStore` + `writer`.
     6. Resets `persistenceLoadFailed = false`, `persistenceLoadErrorMessage = nil`, `persistenceFailureKind = nil`, `hasHydratedOutbox = true`, `catalog.isLoaded = true`.
4. **App UI (`Shiori/Views/Theme/PersistenceRecoveryView.swift` & `RootView.swift`)**:
   - When `libraryStore.isLoaded && libraryStore.persistenceLoadFailed`, `RootView` renders `PersistenceRecoveryView` instead of `TabView` (and suppresses first-launch login sheet).
   - `PersistenceRecoveryView`:
     - `ContentUnavailableView` showing `"ライブラリを読み込めませんでした"` and `persistenceLoadErrorMessage`.
     - Primary CTA (`.borderedProminent`): `"再読み込み"` → `await libraryStore.retryLoadPersistedState()`.
     - Secondary destructive button (`.bordered`, `role: .destructive`): `"データベースを初期化"` — shown **ONLY when `libraryStore.canOfferStoreReset == true`** (hidden on `.migrationError`!), gated behind `.confirmationDialog`, surfacing any error via alert/toast instead of swallowing it.

---

## 6. P1-4 — Default `https://` for Public Hosts, Token-Free Covers & Nuke Coalescing Isolation

### 6.1 Smart Scheme Defaulting (`JellyfinClient.swift`)
- Update `JellyfinClient.normalizeServerURL(_ raw: String) -> String?`:
  - Explicit `http://` or `https://` (case-insensitive): preserve user's scheme.
  - Scheme omitted: parse host from `"http://\(trimmed)"`:
    - Default to `http://` iff `isLocalOrPrivateHost(host)`:
      - `host == "localhost"`, or single-label host (no `.` and not IPv6, e.g. `jellyfin`, `nas`),
      - Local TLD suffix: `.local`, `.lan`, `.home`, `.home.arpa`, `.internal`,
      - Literal IPv4 (`inet_pton(AF_INET, host, &addr) == 1`) or literal IPv6 (`inet_pton(AF_INET6, unbracketed, &addr6) == 1`).
    - Otherwise (public FQDN such as `jf.example.com`, `media.domain.org:8096/jellyfin`): prepend **`https://`**.
- Update `JellyfinError.invalidURL` hint to show `https://jellyfin.example.com`.

### 6.2 Header-Authenticated Covers & Nuke 13.2.3 Coalescing Fix (`JellyfinClient+Library.swift`, `CoverImageCache.swift`, `WoodShelfComponents.swift`)
1. **`JellyfinClient+Library.swift`**:
   - Remove `URLQueryItem(name: "api_key", value: token)` from `coverImageURL(itemId:tag:maxWidth:)`.
   - Add `coverImageURLRequest(itemId:tag:maxWidth:) -> URLRequest?` setting `Authorization: authHeader(token: token)` and `X-Emby-Token: token`.
2. **`CoverImageCache.swift` (Resolving Nuke 13.2.3 `ImageRequestKeys.swift:92-106` Coalescing Key Flaw)**:
   - **Why**: Nuke 13.2.3 keys original-data task coalescing by original `URL` + request options, **ignoring custom `imageID` and HTTP headers**. Without `api_key` in the URL, two accounts on the same server could share a coalesced response.
   - **Fix**:
     1. Disable Nuke's URL-only coalescing (`config.isTaskCoalescingEnabled = false`) — `CoverImageCache` already deduplicates per scoped `bookId#imageTag` key in `inFlight: [String: InFlightLoad]`.
     2. Configure `DataLoader` with `urlCache = nil` AND a custom same-origin redirect delegate (`SameOriginAuthRedirectDelegate`: in `urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)`, if the original request carries `Authorization` or `X-Emby-Token`, permit redirects **only** when `newRequest.url` matches original `scheme`, `host`, and effective `port`; otherwise pass `nil` / cancel redirect so credentials never leak cross-origin!).
     3. Make `pipeline: ImagePipeline` replaceable and add `resetForSessionChange()` (called synchronously from `LibraryStore.rebindToCurrentSession()`): cancels all `inFlight` tasks, invalidates the old pipeline's `DataLoader` session, clears memory + disk caches, bumps `generation`, and instantiates a fresh `ImagePipeline` so zero HTTP connections or tasks cross an account/session boundary!
     4. **Reject stale results at caller delivery**: in `loadCover(...)`, capture `startGeneration = generation`; before returning `result` to the caller, check `guard isCurrent(startGeneration, forKey: key) else { return nil }` so a view never displays a cover from a cleared or previous account!
     5. Build remote requests with `ImageRequest(urlRequest: remoteRequest, processors: [.resize(size: Self.remoteCoverSize)], options: [.disableMemoryCacheWrites, .disableDiskCacheWrites])` and token-free `request.imageID = "shiori-cover/\(key)"`.
3. **`WoodShelfComponents.swift` & `BookmarkThumbnails.swift`**:
   - `CoverSourceResolver.remoteRequest(for cover: CoverDescriptor) -> URLRequest?` calls `jellyfinClient.coverImageURLRequest(itemId: itemId, tag: cover.imageTag)`.
   - `BookCoverArtworkView` and `BookmarkPageThumbView` call `CoverImageCache.shared.loadCover(..., remoteRequest: resolver?.remoteRequest(for: cover))`.

---

## 7. P1-5 — Fail-Closed App Lock & Verified Emergency Reset

### 7.1 Core (`AppLockManager.swift` & `LibraryStore+AccountIsolation.swift`)
1. **`AppLockManager`**:
   - Add `public private(set) var authUnavailableReason: String?` and `public var isAuthUnavailable: Bool { authUnavailableReason != nil }`.
   - Fix `unlock()`: when `authenticator.unavailableReason()` returns a non-nil reason, set `authUnavailableReason = reason`, `lastAuthError = reason`, and **return with `isLocked` still `true` (fail closed!)**.
   - Clear `authUnavailableReason = nil` on successful authentication.
   - Add `public func disableLockAfterDataWipe()` (sets `isLockEnabled = false`, `isLocked = false`, `authUnavailableReason = nil`, `lastAuthError = nil`).
2. **Comprehensive, Async Throwing `LibraryStore.performEmergencyLockReset() async throws`**:
   - Runs inside the serialized persistence barrier and wipes **every** private data surface (never suppresses errors!):
     1. Cancel & wipe all active, queued, and background downloads, `DownloadTransferLedger` records/tombstones, and every file in `downloadManager.booksDirectory` (`try await downloadManager.wipeAllDownloadsAndState()`).
     2. Sign out Jellyfin, delete Keychain token (verify deletion), clear `offlineRetainedScope` and `legacyVerifiedOwner` markers in `defaults`.
     3. Quiesce/shutdown `writer` + `dataStore`, delete the SwiftData store (`storeURL`, `-wal`, `-shm` — wiping **all accounts**, **all `.local` private books**, samples, bookmarks, history, shelves, cached folders, and outbox!), and reopen a fresh clean container via `storeSpec`.
     4. Delete legacy JSON file (`legacyStateURL`) if present.
     5. Delete `EPUBMetaStore` cached metadata/chapter text on disk, and clear `EPUBParser.clearDocumentCache()` + `ImageProcessor.shared.clearCache()`.
     6. Call `CoverImageCache.shared.resetForSessionChange()` and `URLCache.shared.removeAllCachedResponses()`.
     7. Clear all in-memory partitions (`catalog.replaceAll([], rebuildSynchronously: true)`, `hiddenRemoteBooks`, `inactiveAccountRemoteBooks`, `ambiguousLegacyRemoteBooks`, `readingState`, outbox) and bump `activeSessionRevision += 1`.
   - **Invariant**: If ANY step throws, propagate the error and do **NOT** call `lockManager.disableLockAfterDataWipe()`!

### 7.2 UI (`AppLockOverlayView.swift` & `AppLockWindow.swift`)
- When `lockManager.isAuthUnavailable == true`:
  - Show `lockManager.authUnavailableReason`.
  - Primary CTA: `"再試行"` (`Task { await lockManager.unlock() }`).
  - Secondary CTA: `"iOS 設定を開く"` (`openURL(URL(string: UIApplication.openSettingsURLString)!)`).
  - Destructive emergency escape hatch: `"すべてのデータを消去してロックをリセット"` (`role: .destructive`) → `.confirmationDialog` warning that ALL accounts, local imported books, bookmarks, history, and downloads will be permanently erased → awaits `try await onEmergencyReset()` (wired to `libraryStore.performEmergencyLockReset()`):
    - On success: calls `lockManager.disableLockAfterDataWipe()`.
    - On error: displays the error message clearly on the lock screen while keeping the app locked!
- Returning from iOS Settings (`scenePhase == .active`) triggers `lockManager.unlock()`, which immediately detects a newly set device passcode.

---

## 8. P1-6 — Accessibility (VoiceOver, Dynamic Type, Maple Contrast)

### 8.1 Accessible `Button` Tiles (Zero `.onTapGesture` on Book Cards)
Convert all 5 book tile types from `.onTapGesture` to `Button { ... } label: { ... }` with `.buttonStyle(.plain)`:
1. `ShelfBookTile` (`BookshelfShelfTiles.swift`)
2. `CategoryBookTile` (`BookshelfShelfTiles.swift`)
3. `CaptionedBookTile` (`CaptionedBookTiles.swift`)
4. `SeriesVolumeTile` (`SeriesVolumeTile.swift`)
5. `ShelfListRow` (`BookshelfListTiles.swift`) — wrap cover + text metadata in a `Button` and keep the trailing `ellipsis.circle` `Button` as an adjacent sibling (avoiding nested buttons).

Each book `Button` attaches `.bookContextMenu(...)`, `.accessibilityElement(children: .ignore)`, a concise `.accessibilityLabel` (`title`, status, favorite, download state), and `.accessibilityHint`. `ShelfSeriesTile` and `SeriesStackCaptionTile` add `.accessibilityElement(children: .combine)` + `.accessibilityLabel("\(group.name)、全\(group.books.count)冊")`.

### 8.2 VoiceOver Reader Page-Turn Actions
1. **`FullscreenPageViewController` (`PageCurlController.swift`)**: override `accessibilityScroll(_:)` honoring `coordinator.direction(ofSlot: displayedSlotIndex)`, stepping via `coordinator.step(by: delta)`, and posting `UIAccessibility.post(notification: .pageScrolled, argument: announcement)`.
2. **`ReaderView+Canvas.swift`**: attach `.accessibilityAction`s for `"次のページ"`, `"前のページ"`, and `"メニューを表示"` / `"メニューを隠す"` on `readerCanvas`.
3. **`ReaderSlotViewController` (`ZoomableImageView.swift`)**: for image slots, set `scrollView.isAccessibilityElement = true`, `scrollView.accessibilityTraits = .image`, and `scrollView.accessibilityLabel`.

### 8.3 Dynamic Type
- Replace fixed `.font(.system(size: 9/10/17))` across `BookshelfShelfTiles.swift`, `BookBadgesAndMenus.swift`, `CaptionedBookTiles.swift`, `SeriesVolumeTile.swift`, `PageThumbnailsSheet.swift`, `SettingsView.swift`, and `DiscoverView.swift` with semantic styles (`.caption2`, `.caption`, `.body`, `.headline`).
- Replace fixed pixel heights (`.frame(height: 28)`, `minHeight: 33`, `captionHeight: 18`) with `@ScaledMetric(relativeTo: .caption2)` minimum heights.

### 8.4 Maple Theme Secondary Text Contrast (WCAG AA ≥ 4.5:1)
- In `ShioriTheme.swift`:
  - Deepen Maple `secondaryText` to `Color(red: 0.34, green: 0.26, blue: 0.18)` (contrast **6.5:1** on Maple `backgroundBottom`, **8.5:1** on Maple `surface`).
  - Add `tertiaryText`: Maple `Color(red: 0.42, green: 0.33, blue: 0.24)` (≥ 4.7:1 on Maple `surface`), Walnut `Color(red: 0.62, green: 0.56, blue: 0.49)`, System `.tertiary`.
- Replace raw `.foregroundStyle(.secondary)` / `.foregroundStyle(.tertiary)` on Maple/Walnut warm surfaces across `BookshelfView+Layouts.swift`, `BookshelfShelfTiles.swift`, `BookshelfListTiles.swift`, `CaptionedBookTiles.swift`, `BookBadgesAndMenus.swift`, `BookmarksHistoryView.swift`, and `DiscoverView.swift` with `palette.secondaryText` / `palette.tertiaryText`.

---

## 9. P1-7 — Remove Competitor Brand Names & Settings Legal/Support Links

### 9.1 Neutral Reader Preset Labels (`ReaderLayoutOptions.swift` & `Localizable.xcstrings`)
- Preserve `ReaderInteractionMode` enum case names and `String` raw values (`"iBunkoS"`, `"kindle"`, `"books"`) for 100% `Codable` / `UserDefaults` backwards compatibility.
- Update `ReaderInteractionMode.label`:
  - `.iBunkoS` → `ShioriL10n.text("クラシック")` (EN: `"Classic"`)
  - `.kindle` → `ShioriL10n.text("ミニマル")` (EN: `"Minimal"`)
  - `.books` → `ShioriL10n.text("モダン")` (EN: `"Modern"`)
- Add JA/EN translations in `Shiori/Localizable.xcstrings` and scrub competitor brand names from UI strings and `README.md`.

### 9.2 Settings Privacy Policy & Support Links (`SettingsView+Storage.swift`)
- Define `ShioriSupportLinks`:
  - `privacyPolicyURL = URL(string: "https://qleap.jp/shiori/privacy")!`
  - `supportURL = URL(string: "https://github.com/qtmleap/Shiori/issues")!`
- Group native `Link` rows (`"プライバシーポリシー"`, `"サポート"`) cleanly with `"ライセンス"` and `QuantumLeap.Version` in Settings.

---

## 10. P1-8 — iPhone Landscape & `<ruby>` Furigana Rendering

### 10.1 iPhone Landscape Support
- `Shiori/Info.plist`: add `UIInterfaceOrientationLandscapeLeft` and `UIInterfaceOrientationLandscapeRight` to `UISupportedInterfaceOrientations`.
- `ShioriTheme.swift`: update `ShioriLayout.columnCount(for availableWidth: CGFloat, isRegular: Bool)` so iPhone Portrait (`!isRegular && availableWidth <= 540`) stays at 3 columns, while iPhone Landscape (`!isRegular && availableWidth > 540`) computes adaptive 4–6 columns (`targetWidth = 128`).

### 10.2 `<ruby>` / `<rt>` / `<rp>` Extraction & Persistence (`Packages/ShioriCore`)
1. **Model (`EPUBModels.swift`)**:
   - Add `EPUBRubyAnnotation(location: Int, length: Int, reading: String)` (UTF-16 offsets into `body`).
   - Update `EPUBPageContent.text(title: String?, body: String, rubyAnnotations: [EPUBRubyAnnotation] = [])` and `XHTMLContentSegment.text(title:body:rubyAnnotations:)`.
2. **DOM Walker & Text Builder (`EPUBParser+XHTMLContentWalker.swift`, `EPUBParser+XHTMLTextBuilder.swift`)**:
   - Keep `"rp"` and `"rt"` in `skippedTags` for normal traversal; add explicit `case "ruby":` supporting both interleaved (`<ruby>漢<rt>かん</rt>字<rt>じ</rt></ruby>`) and tabular (`<ruby><rb>東</rb><rb>京</rb><rt>とう</rt><rt>きょう</rt></ruby>`) structures.
   - Inside `takeHeadingTitle`, `<ruby>` walks base text only (suppressing `<rt>`).
   - In `XHTMLTextBuilder`: track per-line rubies and shift offsets during `finish()`, enforcing sorted, non-overlapping, in-bounds UTF-16 ranges (`0 <= location && length > 0 && location + length <= body.utf16.count && !reading.isEmpty`).
3. **Structure Cache Version Bump (`EPUBMetaStore.swift`, `EPUBDocument+Persistence.swift`)**:
   - Bump `EPUBMetaRecord.currentVersion` from `4` → `5` and persist/restore `rubyAnnotations: [EPUBRubyAnnotation]?` on `EPUBMetaRecord.PageRecord`.

### 10.3 Rendering & Validation (`Shiori/Views/Reader/`)
1. **Validated Sanitization Against Final Normalized Text (`TextPageTypography.swift`)**:
   - Normalize `body` (`\r\n` → `\n`, `\r` → `\n`, trim trailing whitespace) while building an exact UTF-16 offset map if `\r\n` was present.
   - Validate every `EPUBRubyAnnotation` against the **final normalized string**:
     - Reject empty readings, `location < 0`, `length <= 0`, overflow (`location.addingReportingOverflow(length).overflow`), out-of-bounds (`end > contentUTF16Length`), **out-of-order or overlapping ranges** (`location < previousEnd`, after sorting by `location`), AND ranges that split UTF-16 surrogate pairs or composed-character boundaries (`nsString.rangeOfComposedCharacterSequences(for: range) != range`).
   - Attach valid rubies using the modern non-deprecated iOS 10+ API **`CTRubyAnnotationCreateWithAttributes`**:
     ```swift
     let rubyAttrs: [CFString: Any] = [kCTRubyAnnotationSizeFactorAttributeName: CGFloat(0.5)]
     var text: [Unmanaged<CFString>?] = [nil, nil, nil, nil]
     text[Int(CTRubyPosition.before.rawValue)] = Unmanaged.passUnretained(reading as CFString)
     let annotation = CTRubyAnnotationCreateWithAttributes(.auto, .auto, .before, &text, rubyAttrs as CFDictionary)
     ```
     (`.before` places furigana to the right of vertical-rl columns and above horizontal lines automatically!)
   - Apply tate-chu-yoko only outside ranges that carry a `CTRubyAnnotation`.
2. **Complete Ruby Data Path (Paged + Vertical Webtoon + Horizontal Webtoon)**:
   - **`ReaderSlotViewController+Text.swift`**: `EPUBDocument.textChapter(in:)` returns `(title: String?, body: String, rubyAnnotations: [EPUBRubyAnnotation])?`.
   - **`TextChapterRepresentable.swift:99`** & **`TextChapterView.swift:120`**: add `rubyAnnotations: [EPUBRubyAnnotation]` to `TextChapterRepresentable` and `TextChapterView.Content`, forwarding to `TextChapterRenderer.html(title:body:rubyAnnotations:style:palette:)`.
   - **`TextChapterRenderer.swift`**: splice `<ruby>\(escape(base))<rt>\(escape(reading))</rt></ruby>` using the same validated sorted non-overlapping UTF-16 range sanitizer (applying tate-chu-yoko only outside `<ruby>` tags) and add CSS `ruby{ruby-position:over;-webkit-ruby-position:before;} rt{font-size:0.5em;}`.
   - **`WebtoonReaderView.swift` & `ReflowableTextView.swift`**: pass `rubyAnnotations` to both `TextChapterRepresentable` (vertical Webtoon) and `ReflowableTextView` (horizontal Webtoon: when `rubyAnnotations` is non-empty, render via a self-sizing CoreText `UIViewRepresentable` `CoreTextRubyTextView` using `TextPageTypography`).
3. **Tests**:
   - Update `XHTMLContentWalkerTests.testRubyReadingsAreDropped` → `testRubyAnnotationsArePreservedAndRpDropped` plus multi-pair, tabular `<rb>`/`<rt>`, and malformed/overlapping/split-grapheme rejection tests.

---

## 11. P1-9 — Off-Main CoreText-Safe Pagination, Placeholder Navigation & Bookmark Precision

### 11.1 CoreText-Safe, Cancellable Off-Main Pagination Pipeline (Zero Cross-Thread `CTFrame`s)
1. **Strict Execution-Context Confinement (`TextPaginator.swift`, `TextPageTypography.swift`)**:
   - **Rule**: Apple's CoreText confines `CTFrame` and `CTFramesetter` to one execution context. **NO `CTFrame` or `CTFramesetter` ever crosses thread/actor boundaries — zero `@unchecked Sendable` CoreText wrappers!**
   - **Off-main worker (`TextPaginator.computePagination(...)` on detached task)**:
     1. Builds the chapter's `NSAttributedString` via `TextPageTypography.buildAttributedString(..., checkCancellation: true)` — checking `try Task.checkCancellation()` every 4,096 UTF-16 units during vertical-forms, tate-chu-yoko, and ruby attachment (not just during framing!) so rapid font/rotation changes abort in < 5 ms.
     2. Creates a worker-local `CTFramesetter`, runs the framing loop (checking `try Task.checkCancellation()` every 8 pages), and records **pure `Sendable` UTF-16 page ranges** (`[NSRange]`) and normalized `text` metadata:
        ```swift
        struct TextChapterPaginationResult: Sendable, Equatable {
            let text: String
            let headingLengthUTF16: Int
            let style: TextReadingStyle
            let metrics: TextPageMetrics
            let rubyAnnotations: [EPUBRubyAnnotation] // validated, normalized offsets into `text`
            let pageRanges: [NSRange]
        }
        ```
     3. Drops the worker-local `CTFramesetter` and all worker `CTFrame`s before returning `TextChapterPaginationResult` to `@MainActor`!
   - **On `@MainActor` (`TextChapterLayout` & `PaginatedTextPageView`)**:
     - `TextChapterLayout` is `@MainActor final class` holding the `TextChapterPaginationResult` plus a bounded `@MainActor`-only single-page `CTFrame` cache (`cachedFrames: [Int: CTFrame]`, capacity 3 — current + immediate neighbours).
     - `layout.frame(forPageIndex index: Int) -> CTFrame?` builds **ONLY that single visible page's `CTFrame` on `@MainActor`** (~0.3–0.6 ms per page, tiny memory, crisp vector text at any zoom):
       - Slices the attributed range `[L, min(L + N + lookahead, text.utf16.count))` (preserving exact heading/body font, paragraphStyle, verticalForms, tateChuYoko, and validated ruby annotations for that page window) and creates a single `CTFrame` with `CTFramesetterCreateFrame(sliceFramesetter, CFRange(location: 0, length: N), path, attributes)`.
       - **Bit-exact parity test required**: verify in `ShioriTests+TextPagination.swift` that `computePagination` + `@MainActor` single-page `CTFrame` reconstruction produces identical `pageRanges`, identical `CTFrameGetVisibleStringRange` lengths, and identical line ranges as synchronous full-chapter `TextPaginator.paginate` across vertical, horizontal, heading, tate-chu-yoko, ruby, and 100k-char documents!
2. **Deduplicated Async Cache with Idempotent Waiter Release (`TextPaginationCache.swift`)**:
   - Keep synchronous `layout(...)` ONLY for unit tests.
   - Primary production API:
     - `func cachedLayout(for key: TextPaginationKey) -> TextChapterLayout?` (O(1) synchronous `@MainActor` LRU hit; key digests `title`, `body`, `rubyAnnotations`, `style`, and `metrics`).
     - `func paginate(_ request: TextPaginationRequest, priority: TaskPriority = .userInitiated) async -> TextChapterLayout?`:
       - Deduplicates concurrent callers in `inFlight: [TextPaginationKey: InFlightJob]`.
       - **Idempotent waiter release**: each caller registers a unique `waiterID = UUID()` into `job.waiters: Set<UUID>`. Both `onCancel` and normal exit call `releaseWaiter(waiterID, for: key)` which performs `job.waiters.remove(waiterID)` — strictly idempotent (zero possibility of double-decrement!). Cancels the detached task only when `job.waiters.isEmpty`.

### 11.2 Placeholder Navigation & Cursor Safety (`PageCurlContainer+*.swift`)
1. **Explicit Per-Slot Pagination State (Never Fake `pageCount == 1`)**:
   - Track `enum SlotPaginationState { case pending(requestToken: UUID); case ready(TextChapterLayout) }` in `slotPaginationStates: [Int: SlotPaginationState]`.
   - Image slots have no entry (always 1 page). A `.pending` text slot is **NEVER** treated as `pageCount == 1`!
2. **Request Tokens, Navigation Tokens, Slot Revision & Target Controller Identity**:
   - Maintain `navigationToken: Int` (incremented on every `openFirstPage`, `jump`, `reload`, `reflowTextIfNeeded`, `adopt`, or `step` commit).
   - Every async pagination task captures `(requestToken, navigationToken, textGeneration, lastSlotsRevision, documentID, weak targetController)`.
   - On `@MainActor` completion, verify ALL tokens still match before applying; discard silently if stale!
3. **Preserve Unconsumed Steps, Defer `setViewControllers`, & Re-Key Controller Cache**:
   - While the displayed text slot is `.pending`:
     - `step(by: delta)` accumulates into `queuedSteps` WITHOUT stepping across chapters and WITHOUT calling `recordProgress` (preserving the restored reading cursor!).
     - `pageViewController(_:viewControllerBefore/After:)` returns `nil` for a `.pending` source slot.
   - When `.ready(layout)` resolves for the displayed slot:
     1. Compute target `subPageIndex` (from `pendingJumpProgress`, `pendingAnchorAtEndSlots.remove(slot)`, or `restoredPage(inSlot:)`).
     2. **Re-key controller cache safely**: remove the visible controller from `cache` under its old `ReaderPageAddress`, call `visible.showTextPage(subPage, of: layout, generation: textGeneration)`, update `displayedPage = visible.page`, then `store(visible)` under its new `ReaderPageAddress`!
     3. Call `refreshDisplayedEndState()`.
     4. **Defer UIKit mutations during active transitions**: if `isTransitioning` is `true`, mark `neighbourReloadPending = true` and let `finishTransition()` drain `queuedSteps` and reload neighbours; otherwise call `setNeedsNeighbourReload()`, drain `queuedSteps` cleanly against the true `layout.pageCount`, and warm `slot ± 1` at `.utility` priority!
4. **Teardown & Structural Invalidation**:
   - Cancel and clear all `activePaginationTasks` and `slotPaginationStates` on `invalidateCache()`, `updateTextLayoutKey()`, `reload(atSlot:)`, document change (`lastDocumentID`), `dismantleUIViewController`, and `Coordinator.deinit`.
- **Performance Target**: In `PerformanceTextLoadTests.testHundredThousandCharacterDocumentIsReleasedAfterReaderTeardown`, `MainStallProbe.maxGapMilliseconds` drops from ~3,900 ms to **< 150 ms** (tighten `TextBudget.hostedStall` from `10_000 ms` to `1_000 ms`).

### 11.3 Bookmark Precision (`chapterProgress: Double?`), Exact Membership & Explicit Jump Requests
1. **Model & SwiftData (`Bookmark.swift`, `ShioriSwiftDataEntities.swift`)**:
   - Add `public var chapterProgress: Double?` (default `nil`) to `ShioriBookmark` and `CachedBookmarkEntity` (purely additive optional column; automatic lightweight migration).
   - `ShioriBookmark.pageLabel`: when `let cp = chapterProgress`, format `"P.\(pageIndex + 1) (\(Int((cp * 100).rounded()))%)"` (else `"P.\(pageIndex + 1) / \(totalPages)"`).
2. **Multi-Bookmark per Text Chapter with Exact Membership (`ReadingStateStore.swift`, `LibraryStore+ReadingProgress.swift`)**:
   - Sort `bookmarksByBookId[bookId]` by `(pageIndex, chapterProgress ?? 0)`.
   - Add `readingState.bookmark(forBookId:pageIndex:where:)`:
     - **Paged text mode (NO `1e-5` tolerance!)**: query `controllerBox.controller?.activeTextPageMatch()` which returns `(layout: TextChapterLayout, subPageIndex: Int)` (or closure `matches: (Double) -> Bool = { layout.pageIndex(forProgress: $0) == subPageIndex }`). Match the first bookmark on `pageIndex` where `layout.pageIndex(forProgress: mark.chapterProgress ?? 0) == subPageIndex`! This creates a strict, exact partition of `[0, 1]` across sub-pages with zero boundary ambiguity or overlap.
     - **Webtoon text mode**: match bookmark whose `chapterProgress ?? 0` falls within the current viewport progress span `[displayedChapterProgress - 0.02, displayedChapterProgress + 0.02]`.
     - **Image mode**: match `mark.pageIndex == pageIndex`.
   - `LibraryStore.upsertBookmark(existingId:book:pageIndex:totalPages:chapterTitle:chapterProgress:note:ribbonColor:)`:
     - If `existingId` matches an existing bookmark, updates THAT bookmark in place (prevents spread-mode duplicates when editing a bookmark on page 2 of a spread!).
     - Else if `chapterProgress == nil`, updates existing image bookmark on `pageIndex` if present; otherwise inserts a new bookmark with `chapterProgress`.
3. **Explicit Jump Requests & Same-Chapter Bookmark Jumps (`ReaderView.swift`, `ReaderView+Actions.swift`, `WebtoonTextFeed.swift`, `PageCurlContainer+Navigation.swift`)**:
   - Introduce `struct ReaderJumpRequest: Equatable { let id: UUID; let pageIndex: Int; let chapterProgress: Double? }`:
     - Enables jumping to a bookmark inside the **same** chapter (same `pageIndex`, different `chapterProgress`) in both Paged and Webtoon modes!
     - **Fixes `WebtoonTextFeed.swift:55-61`**: replace the unconditional `progressStore?.setProgress(0, forPage: page)` on `onChange(of: currentPage)` with an explicit `jumpRequest` handler that sets `progressStore?.setProgress(request.chapterProgress ?? 0, forPage: request.pageIndex)` and passes `targetProgress = request.chapterProgress ?? 0` into `position.jump(to: request.pageIndex, progress: targetProgress)` so horizontal text bookmark jumps land at the exact saved `chapterProgress` instead of resetting to `0`!
   - Fix `ReaderView.activeBookmark`: consult `currentSlot` **only** when `settings.layoutMode == .paged`; lower `refreshDisplayedChapterProgress()` change threshold to `1e-5` and track `displayedTextSubPage` so every single sub-page turn refreshes `activeBookmark` and the hanging ribbon.
   - Add `initialChapterProgress: Double? = nil` to `ReaderLaunchRequest` and `ReaderResume.prepare(...)` so opening a text bookmark from `BookmarksHistoryView`, `BookDetailSheet`, or `PageThumbnailsSheet` lands at the exact saved position.

---

## 12. P2-1 through P2-4 — Polish, Security Limits, Migration & UX

### 12.1 P2-1 — Extraction Caps, Bounded Download & Processing Concurrency, & Actual Quality Recording
1. **64 MiB Per-Entry Extraction Cap Across ALL Archive Extractors**:
   - Define shared constant `EPUBParser.maxEntryBytes = 64 << 20` (64 MiB) and `EPUBParser.maxArchiveTotalBytes = 2 << 30` (2 GiB).
   - Enforce inside `archive.extract(...)` callback (throwing `EPUBExtractionLimitError.entryTooLarge` before exceeding cap) in all three places:
     1. `EPUBDocument.swift` (`extractData`)
     2. `EPUBParser+CoverExtraction.swift:31` (`decode`)
     3. `EPUBCompressor.swift:92` (`sourceArchive.extract`, also tracking cumulative extracted bytes against `maxArchiveTotalBytes`).
2. **Separately Bounded Network & Processing Queues (`DownloadManager+Queue.swift`, NEW)**:
   - Network queue: `maxConcurrentDownloads = 3` via FIFO `pendingQueue: [QueuedDownload]`.
   - Post-download validation/compression queue: `maxConcurrentProcessing = 1` via FIFO `processingQueue: [PendingProcessingItem]` so 3 finished downloads never run 3 concurrent `EPUBCompressor` jobs simultaneously!
   - `activeDownloadCount = activeTasks.count + activeCompressionTasks.count + pendingQueue.count + processingQueue.count`.
   - **Protect queued books from reconciliation hiding (`LibraryStore+JellyfinSync.swift:17-20`)**: `DownloadManager.isTransferInFlight(bookId:)` returns `true` for `activeTasks`, `activeCompressionTasks`, `pendingQueue`, AND `processingQueue`!
3. **Actual Compression Quality Recording (`DownloadValidator.swift`, `DownloadManager+SessionDelegate.swift`, `LibraryStore+Downloads.swift`, `LibraryStore+Optimization.swift`)**:
   - `DownloadProcessingJob.run` returns `ProcessedDownload(url: URL, size: Int64, appliedQuality: DownloadQuality)`: sets `appliedQuality = quality` ONLY when compressed output is strictly smaller AND passes `validate(compressedURL)`; otherwise `.original`.
   - `DownloadCommitContext` carries `appliedQuality`, stores `lastAppliedQualityById[bookId] = appliedQuality`, and `LibraryStore.finalizeDownloadedBook` records `book.optimizedQuality = appliedQuality == .original ? nil : appliedQuality`.
   - **Batch optimization fix (`LibraryStore+Optimization.swift:269`)**: in `recordOptimization`, update `item.optimizedQuality = quality` **ONLY when `replaced == true`** (`result.compressedBytes > 0 && result.compressedBytes < result.originalBytes`). When `replaced == false`, **retain the previous `item.optimizedQuality`** (never falsely stamp a quality that was not applied!).

### 12.2 P2-2 — SwiftData Automatic Lightweight Migration & Memory-Warning Eviction
1. **Automatic Lightweight Migration (Resolving 5-Entity `HEAD` vs 6-Entity Working Tree Schema Gap)**:
   - **Why automatic lightweight migration instead of a partial `VersionedSchema`**:
     - `HEAD` shipped an unversioned **5-entity** store (`CachedBookEntity` without the 7 newly added optional columns + 4 other entities).
     - The current working tree has an unversioned **6-entity** store (adds `PendingRemoteMutationEntity` + 7 optional `CachedBookEntity` attributes).
     - Adding `CachedBookmarkEntity.chapterProgress: Double?` is also purely additive (optional column).
     - Introducing a staged `VersionedSchema`/`SchemaMigrationPlan` that only recognizes the 6-entity source risks SwiftData `NSCocoaErrorDomain` error `134504` ("unknown model version") on 5-entity `HEAD` stores. Because every single evolution (`HEAD` 5-entity → working tree 6-entity → remediation +`chapterProgress: Double?`) is strictly additive (new entity + optional attributes), **SwiftData automatic lightweight migration** safely upgrades **both** 5-entity and 6-entity unversioned stores without version-hash mismatch!
   - **Unify BOTH container factories**: `ShioriPersistenceSchema.makeContainer(inMemory:)` (`ShioriPersistenceSchema.swift`) and `ShioriPersistenceSchema.makeContainer(url:)` (`ShioriSwiftDataStore.swift`) delegate to a single `ShioriPersistenceSchema.makeContainer(spec: PersistenceStoreSpec)` so both factories share identical schema and configuration behavior.
   - **Mandatory real-disk upgrade tests on Simulator (`PersistenceMigrationTests.swift`)**:
     1. Build a real on-disk unversioned **5-entity `HEAD`** SQLite store fixture, populate books/bookmarks/history/shelves/folders, release its container, reopen via `ShioriPersistenceSchema.makeContainer(url:)`, and assert 100% lossless migration (`chapterProgress == nil` + all fields intact + new `PendingRemoteMutationEntity` & `chapterProgress` writes persist).
     2. Build a real on-disk unversioned **6-entity** SQLite store fixture (matching pre-remediation working tree without `CachedBookmarkEntity.chapterProgress`), populate all 6 entities, release its container, reopen via `ShioriPersistenceSchema.makeContainer(url:)`, and assert 100% lossless migration + `chapterProgress` persistence.
2. **Memory-Warning Eviction**:
   - `CoverImageCache`: add `clearMemoryCache()` (evicts `decodedCovers` + `ImageCache.shared`, keeps disk cache) and subscribe to `UIApplication.didReceiveMemoryWarningNotification`.
   - `TextPaginationCache`: subscribe to `UIApplication.didReceiveMemoryWarningNotification` → `removeAll()` (safe because the visible `ReaderSlotViewController` retains its own active `TextChapterLayout`).
   - `ShioriApp`: register one process-level `didReceiveMemoryWarningNotification` observer (disabled when `isHostingUnitTests`) calling `CoverImageCache.shared.clearMemoryCache()`, `EPUBParser.clearDocumentCache()`, and `ImageProcessor.shared.clearCache()`.

### 12.3 P2-3 — Visual Polish & Hardware Keyboard Shortcuts
1. **System-Aware Default Theme**: Change `ReaderSettings.init` default `shelfAppearance: ShelfAppearance = .system` (existing users keep their serialized preference).
2. **Suppress Duplicate HUD Subtitle (`ReaderHUDTopBar.swift`)**: Add `distinctChapterSubtitle` comparing normalized `chapter` against `title` (case-insensitive, publisher-suffix-stripped); omit when identical.
3. **Title Truncation & `%` Rounding**:
   - `.lineLimit(2)` with `@ScaledMetric` uniform footer heights on `ShelfBookTile`, `ShelfSeriesTile`, `CategoryBookTile`, `CaptionedBookTile`, and `SeriesStackCaptionTile`.
   - `ReadingProgressMath.displayPercent(progress:isCompleted:) -> Int` (`100` iff completed; `0` if `<= 0`; `1...99` rounded otherwise) used in `BookDetailSheet`, `ContinueReadingProgress`, `ReaderView+Canvas`, and `ReaderHUDBottomBar`.
4. **Adaptive iPad Thumbnails (`PageThumbnailsSheet.swift`)**: Compute columns via `ShioriLayout.thumbnailColumnCount(for: availableWidth, isRegular:)` using `.onGeometryChange`.
5. **Hardware Keyboard Shortcuts (`ReaderKeyboardBridge.swift` + `PageCurlController.swift`)**:
   - Active in both Paged and Webtoon modes, disabled when any sheet (`showingSettingsSheet || showingBookmarkSheet || showingThumbnailsSheet`) is presented:
     - `←` / `→`: turn page respecting active `pageDirection`.
     - `Space` / `Shift+Space`: next / previous page.
     - `Esc`: hide HUD if shown, else flush progress & dismiss reader.
     - `Cmd+D` / `B`: open bookmark sheet.

### 12.4 P2-4 — Next-Volume Transition, Dynamic Storefront Locale & README
1. **Next-Volume Transition (`CatalogStore+SeriesNavigation.swift`, `ReaderNextVolumeOverlay.swift`, `ReaderView.swift`, `RootView.swift`)**:
   - `CatalogStore.nextVolume(after book: MangaItem) -> MangaItem?` returns volume $N+1$ in `seriesBooks(named: derived(for: book).seriesName)`.
   - On the final page (when `nextVolume != nil`), display a floating pill `"次の巻へ: \(next.displayTitle)"`. Tapping flushes progress, dismisses, and calls `onOpenNextVolume(next)` wired to `RootView.openBook`.
2. **Dynamic Storefront Locale (`ShioriApp.swift:59`)**:
   - Replace hardcoded `"JP"` with `Locale.current.region?.identifier.uppercased() ?? "US"`.
3. **`README.md`**:
   - Update feature list (neutral preset names, biometric/device-passcode App Lock, local EPUB/CBZ/ZIP import, `<ruby>` furigana, iPhone/iPad landscape, next-volume transition) and CI/CD & TestFlight secrets table.

---

## 13. Strict File Partition & Wave-by-Wave Implementation Plan (Zero Overlap)

### Wave Schedule & Dependencies
- **Wave 0 (Immediate, Independent)**:
  - **Track C (CI/CD)**: P0-2 (`.github/workflows/integration.yaml`, `.github/workflows/deployment.yaml`, `fastlane/Fastfile`).
- **Wave 1 (Parallel Core + Independent App/UI)**:
  - **Track A (Core — Opus)**: All `Packages/ShioriCore/Sources/ShioriCore/` changes (P0-1, P1-1..P1-5, P1-7..P1-9, P2-1..P2-4) implementing Section 0's frozen public API contract + `ShioriCoreTests`.
  - **Track B1 (App/UI — Sonnet, starts immediately in parallel with Track A)**:
    - UI & Layout work independent of new Core APIs: `Info.plist`, `ShioriTheme.swift`, `AppToast.swift`, `BookshelfShelfTiles.swift`, `BookshelfListTiles.swift`, `CaptionedBookTiles.swift`, `SeriesVolumeTile.swift`, `BookshelfView+Layouts.swift`, `ZoomableImageView.swift`, `ReaderHUDTopBar.swift`, `ReaderHUDBottomBar.swift`, `PageThumbnailsSheet.swift`, `ReaderKeyboardBridge.swift`, `ReaderNextVolumeOverlay.swift`, `SettingsView+Storage.swift`.
    - CoreText-safe Reader Text Engine & Placeholder Navigation (P1-8/P1-9): `TextPageTypography.swift`, `TextPaginator.swift`, `TextPaginationCache.swift`, `PaginatedTextPageView.swift`, `TextChapterRenderer.swift`, `TextChapterRepresentable.swift`, `TextChapterView.swift`, `ReflowableTextView.swift`, `ReaderSlotViewController+Text.swift`, `PageCurlContainer+*.swift`, `PageCurlController.swift`, `WebtoonTextFeed.swift`, `WebtoonReaderView.swift`, `ReaderTextNavigation.swift`.
- **Wave 2 (App Integration Wiring — Sonnet, immediately after Wave 1A compiles)**:
  - **Track B2 (App/UI — Sonnet)**:
    - `ShioriApp.swift`, `RootView.swift`, `PersistenceRecoveryView.swift`, `BookDetailSheet.swift`, `BookBadgesAndMenus.swift`, `BookshelfView.swift`, `BookshelfView+Toolbar.swift`, `BookshelfView+Sections.swift`, `DownloadsView.swift`, `WoodShelfComponents.swift`, `BookmarkThumbnails.swift`, `BookmarksHistoryView.swift`, `SeriesDetailView.swift`, `AuthorWorksView.swift`, `DiscoverView.swift`, `DiscoverSeriesGridView.swift`, `TitlesDirectoryView.swift`, `SettingsView.swift`, `SettingsView+Sections.swift`, `AppLockOverlayView.swift`, `AppLockWindow.swift`, `ReaderView.swift`, `ReaderView+Actions.swift`, `ReaderView+Canvas.swift`, `ReaderView+HUD.swift`, `BookmarkEditorSheet.swift`, `Localizable.xcstrings`.
- **Wave 3 (Tests, Lint & Docs Verification)**:
  - **Track A (`ShioriCoreTests` — Opus)** + **Track B (`ShioriTests` — Sonnet)** + **Track C (`README.md`)**, followed by `swiftlint --strict`, `swiftformat --lint .`, `ShioriCoreTests`, and `ShioriTests` on iOS Simulator.

### Track A — Core (`Packages/ShioriCore/` — Opus)
| File | Items | Line Budget |
|---|---|---|
| `Engine/EPUBModels.swift` | P1-8 | ~95 |
| `Engine/EPUBDocument.swift` | P2-1 | ~365 |
| `Engine/EPUBDocument+Persistence.swift` | P1-8 | ~125 |
| `Engine/EPUBMetaStore.swift` | P1-8 | ~135 |
| `Engine/EPUBParser+CoverExtraction.swift` | P2-1 | ~105 |
| `Engine/EPUBCompressor.swift` | P2-1 | ~175 |
| `Engine/EPUBParser+XHTMLContentWalker.swift` | P1-8 | ~290 |
| `Engine/EPUBParser+XHTMLTextBuilder.swift` | P1-8 | ~195 |
| `Engine/EPUBParser+TextExtraction.swift` | P1-8 | ~90 |
| `Engine/ImageProcessor.swift` | P2-2 | ~245 |
| `Models/Bookmark.swift` | P1-9 | ~120 |
| `Models/ReaderLayoutOptions.swift` | P1-7 | ~135 |
| `Models/ReaderSettings.swift` | P2-3 | ~140 |
| `Models/ReadingProgressMath.swift` | P2-3 | ~315 |
| `Services/AppLockManager.swift` | P1-5 | ~205 |
| `Services/CatalogStore+SeriesNavigation.swift` *(NEW)* | P2-4 | ~35 |
| `Services/CoverImageCache.swift` | P1-4, P2-2 | ~385 |
| `Services/DownloadManager.swift` | P1-2, P2-1 | ~385 |
| `Services/DownloadManager+Queue.swift` *(NEW)* | P1-2, P2-1 | ~175 |
| `Services/DownloadManager+SessionDelegate.swift` | P1-2, P2-1 | ~295 |
| `Services/DownloadTransferLedger.swift` *(NEW)* | P1-2 | ~150 |
| `Services/DownloadValidator.swift` | P1-2, P2-1 | ~225 |
| `Services/JellyfinClient.swift` | P1-3, P1-4 | ~315 |
| `Services/JellyfinClient+Authentication.swift` | P1-3 | ~135 |
| `Services/JellyfinClient+Library.swift` | P1-4 | ~125 |
| `Services/JellyfinReconciliationModels.swift` | P1-3 | ~355 |
| `Services/LibrarySyncPlanner+Reconciliation.swift` | P1-3 | ~170 |
| `Services/LibraryStore.swift` | P1-2, P1-3 | ~355 |
| `Services/LibraryStore+AccountIsolation.swift` *(NEW)* | P1-3, P1-5 | ~285 |
| `Services/LibraryStore+Downloads.swift` | P0-1, P1-2, P2-1 | ~180 |
| `Services/LibraryStore+Import.swift` | P1-1, P1-3 | ~170 |
| `Services/LibraryStore+JellyfinSync.swift` | P1-3, P2-1 | ~340 |
| `Services/LibraryStore+Loading.swift` | P1-3 | ~255 |
| `Services/LibraryStore+Optimization.swift` | P2-1 | ~340 |
| `Services/LibraryStore+ReadingProgress.swift` | P1-9 | ~245 |
| `Services/LibraryStore+RemoteOutboxFlush.swift` | P1-3 | ~360 |
| `Services/ReadingStateStore.swift` | P1-3, P1-9 | ~355 |
| `Services/ShioriPersistenceSchema.swift` | P1-3, P2-2 | ~195 |
| `Services/ShioriPersistenceWriter.swift` | P1-3, P1-5 | ~205 |
| `Services/ShioriSwiftDataEntities.swift` | P1-9, P2-2 | ~360 |
| `Services/ShioriSwiftDataStore.swift` | P1-3, P2-2 | ~215 |
| `Tests/ShioriCoreTests/*` (updated + `MultiAccountIsolationTests.swift`, `EPUBSecurityLimitsTests.swift`, `BackgroundDownloadLedgerTests.swift`) | All Core | ≤ 400 each |

### Track B — App (`Shiori/` & `ShioriTests/` — Sonnet)
| File | Items | Line Budget |
|---|---|---|
| `Shiori/Info.plist` | P1-1, P1-8 | ~90 |
| `Shiori/ShioriApp.swift` | P1-2, P2-2, P2-4 | ~140 |
| `Shiori/Localizable.xcstrings` | P0-1..P2-4 | — |
| `Shiori/Views/RootView.swift` | P1-2, P1-3, P1-5, P1-9, P2-4 | ~310 |
| `Shiori/Views/Theme/AppToast.swift` *(NEW)* | P1-2 | ~95 |
| `Shiori/Views/Theme/PersistenceRecoveryView.swift` *(NEW)* | P1-3 | ~105 |
| `Shiori/Views/Theme/ShioriTheme.swift` | P1-6, P1-8, P2-3 | ~335 |
| `Shiori/Views/Bookshelf/WoodShelfComponents.swift` | P1-4 | ~225 |
| `Shiori/Views/Bookshelf/BookDetailSheet.swift` | P0-1, P1-2, P1-9, P2-3 | ~245 |
| `Shiori/Views/Bookshelf/BookBadgesAndMenus.swift` | P0-1, P1-6 | ~275 |
| `Shiori/Views/Bookshelf/BookshelfView.swift` | P1-1 | ~260 |
| `Shiori/Views/Bookshelf/BookshelfView+Toolbar.swift` | P1-1 | ~150 |
| `Shiori/Views/Bookshelf/BookshelfView+Sections.swift` | P0-1, P1-1, P1-2 | ~175 |
| `Shiori/Views/Bookshelf/BookshelfView+Layouts.swift` | P1-6 | ~195 |
| `Shiori/Views/Bookshelf/BookshelfShelfTiles.swift` | P1-2, P1-6, P2-3 | ~215 |
| `Shiori/Views/Bookshelf/BookshelfListTiles.swift` | P1-6, P2-3 | ~165 |
| `Shiori/Views/Bookshelf/CaptionedBookTiles.swift` | P1-6, P2-3 | ~180 |
| `Shiori/Views/Bookshelf/SeriesDetailView.swift` | P1-2 | ~110 |
| `Shiori/Views/Bookshelf/SeriesVolumeTile.swift` | P1-6 | ~135 |
| `Shiori/Views/Bookshelf/AuthorWorksView.swift` | P1-2 | ~80 |
| `Shiori/Views/Discover/DiscoverView.swift` | P1-2, P1-6 | ~275 |
| `Shiori/Views/Discover/DiscoverSeriesGridView.swift` | P1-2 | ~80 |
| `Shiori/Views/Discover/TitlesDirectoryView.swift` | P1-2 | ~120 |
| `Shiori/Views/Bookmarks/BookmarksHistoryView.swift` | P1-2, P1-6, P1-9 | ~290 |
| `Shiori/Views/Bookmarks/BookmarkThumbnails.swift` | P1-4 | ~115 |
| `Shiori/Views/Library/DownloadsView.swift` | P0-1, P1-2 | ~155 |
| `Shiori/Views/Settings/AppLockOverlayView.swift` | P1-5 | ~140 |
| `Shiori/Views/Settings/AppLockWindow.swift` | P1-5 | ~205 |
| `Shiori/Views/Settings/SettingsView.swift` | P1-2, P1-3 | ~135 |
| `Shiori/Views/Settings/SettingsView+Sections.swift` | P1-6 | ~195 |
| `Shiori/Views/Settings/SettingsView+Storage.swift` | P1-2, P1-7 | ~170 |
| `Shiori/Views/Reader/TextPageTypography.swift` | P1-8, P1-9 | ~265 |
| `Shiori/Views/Reader/TextPaginator.swift` | P1-8, P1-9 | ~265 |
| `Shiori/Views/Reader/TextPaginationCache.swift` | P1-9, P2-2 | ~180 |
| `Shiori/Views/Reader/PaginatedTextPageView.swift` | P1-9 | ~60 |
| `Shiori/Views/Reader/TextChapterRenderer.swift` | P1-8 | ~295 |
| `Shiori/Views/Reader/TextChapterRepresentable.swift` | P1-8 | ~110 |
| `Shiori/Views/Reader/TextChapterView.swift` | P1-8 | ~305 |
| `Shiori/Views/Reader/ReflowableTextView.swift` | P1-8 | ~145 |
| `Shiori/Views/Reader/ReaderSlotViewController+Text.swift` | P1-8, P1-9 | ~95 |
| `Shiori/Views/Reader/PageCurlContainer+TextPages.swift` | P1-9 | ~285 |
| `Shiori/Views/Reader/PageCurlContainer+Coordinator.swift` | P1-9 | ~195 |
| `Shiori/Views/Reader/PageCurlContainer+Cache.swift` | P1-9 | ~180 |
| `Shiori/Views/Reader/PageCurlContainer+Navigation.swift` | P1-6, P1-9, P2-4 | ~375 |
| `Shiori/Views/Reader/PageCurlController.swift` | P1-6, P1-9, P2-3 | ~180 |
| `Shiori/Views/Reader/ZoomableImageView.swift` | P1-6 | ~225 |
| `Shiori/Views/Reader/ReaderKeyboardBridge.swift` *(NEW)* | P2-3 | ~110 |
| `Shiori/Views/Reader/ReaderNextVolumeOverlay.swift` *(NEW)* | P2-4 | ~85 |
| `Shiori/Views/Reader/ReaderView.swift` | P1-9, P2-3, P2-4 | ~340 |
| `Shiori/Views/Reader/ReaderView+Actions.swift` | P1-9 | ~360 |
| `Shiori/Views/Reader/ReaderView+Canvas.swift` | P1-6, P1-8, P2-3 | ~215 |
| `Shiori/Views/Reader/ReaderView+HUD.swift` | P2-4 | ~145 |
| `Shiori/Views/Reader/ReaderHUDTopBar.swift` | P2-3 | ~290 |
| `Shiori/Views/Reader/ReaderHUDBottomBar.swift` | P2-3 | ~175 |
| `Shiori/Views/Reader/ReaderTextNavigation.swift` | P1-9 | ~155 |
| `Shiori/Views/Reader/BookmarkEditorSheet.swift` | P1-9 | ~130 |
| `Shiori/Views/Reader/PageThumbnailsSheet.swift` | P1-6, P1-9, P2-3 | ~255 |
| `Shiori/Views/Reader/WebtoonReaderView.swift` | P1-8, P1-9 | ~285 |
| `Shiori/Views/Reader/WebtoonTextFeed.swift` | P1-9 | ~395 |
| `ShioriTests/*` (updated + `ShioriTests+RubyRendering.swift`, `ShioriTests+BookmarkPrecision.swift`, `ShioriTests+AccessibilityAndContrast.swift`) | All App | ≤ 400 each |

### Track C — CI/CD & Docs
| File | Items |
|---|---|
| `.github/workflows/integration.yaml` | P0-2 |
| `.github/workflows/deployment.yaml` | P0-2 |
| `fastlane/Fastfile` | P0-2 |
| `README.md` | P2-4 |

---

## 14. Required Verification & Test Matrix

| Item | Target Suite | Mandatory Automated Tests |
|---|---|---|
| **P0-1** | `ShioriCoreTests` + `ShioriTests` | `removeLocalBook` resolves stored row, rejects `.jellyfin` (even with spoofed caller struct) & preserves its outbox; `deleteDownloadedFile` rejects `.local`/`.sample` and preserves `.jellyfin` bookmarks, history, shelves, progress, and outbox; `RemoteOutboxReconciliationTests.swift:188` updated; account wipe cleans hidden/inactive/ambiguous indexes. |
| **P0-2** | CI static check | Verify `grep -Eq 'Executed [1-9][0-9]* tests?'` in both `ShioriCoreTests` and `ShioriTests` steps; `ruby -c fastlane/Fastfile`; `plutil -lint Shiori/Info.plist`. |
| **P1-1** | `ShioriCoreTests` | `importLocalBooks` imports valid EPUB + CBZ + ZIP, deletes corrupt temp files, prunes samples once real book imported, reports partial errors accurately. |
| **P1-2** | `ShioriCoreTests` | `DownloadTransferLedger` persists active attempts & cancellation tombstones; cold-launch reconciliation cancels OS tasks matching tombstones/stale tokens (never resurrects cancelled transfers); serialized delegate delivery + durability barrier waits for `finalizeDownloadedBook` + `writer.flush()` before invoking system completion handler once; cross-origin download redirect is rejected; `LibraryStore.onDownloadEvent` delivers `.completed` and `.failed`. |
| **P1-3** | `ShioriCoreTests` + `ShioriTests` | Synchronous `JellyfinClient` session observer rebinds `LibraryStore` without SwiftUI; two accounts `(srv-1, user-A)` & `(srv-1, user-B)` syncing identical item IDs produce 0 collisions, reserve inactive/ambiguous IDs during insertion, isolate `catalog` (synchronous snapshot replacement), filter annotations before `historyLimit`, scope folder cache by `(serverId, userId)`, skip (never delete) inactive-account outbox mutations, preserve unverified legacy rows separately, enforce explicit single `offlineRetainedScope` when signed out, reject absent books in `activeBook(id:)`, sanitize unsafe item IDs, derive deterministic fallback server IDs; `retryLoadPersistedState()` & `resetCorruptedPersistentStore()` quiesce/release old container before moving SQLite/WAL/SHM as a unit into protected Application Support backups, and refuse reset on `.migrationError`. |
| **P1-4** | `ShioriCoreTests` | `normalizeServerURL` defaults public FQDNs to `https://` and local/LAN/IP hosts to `http://`; `coverImageURL` contains zero `api_key`; `coverImageURLRequest` sets auth headers; `CoverImageCache` disables Nuke coalescing, recreates `ImagePipeline` on `resetForSessionChange()`, rejects stale results at caller delivery, and blocks cross-origin authenticated cover redirects. |
| **P1-5** | `ShioriCoreTests` + `ShioriTests` | `unlock()` with `unavailableReason() != nil` stays locked and sets `isAuthUnavailable`; `performEmergencyLockReset()` wipes all accounts, local books, legacy JSON, EPUB meta/text caches, covers, credentials, and transfers; failure during wipe throws and keeps lock enabled; `disableLockAfterDataWipe()` runs only after verified success. |
| **P1-6** | `ShioriTests` | WCAG 2.1 relative-luminance contrast ≥ 4.5:1 for Maple & Walnut `primaryText`/`secondaryText` on `backgroundTop`, `backgroundBottom`, and `surface`; `accessibilityScroll` respects RTL/LTR. |
| **P1-7** | `ShioriCoreTests` | `ReaderInteractionMode` raw values `"iBunkoS"`/`"kindle"`/`"books"` round-trip; `.label` contains zero competitor brand names. |
| **P1-8** | `ShioriCoreTests` + `ShioriTests` | `XHTMLContentWalkerTests` verifies interleaved + tabular `<rb>`/`<rt>` ruby preservation, `<rp>` stripping, multi-line UTF-16 offsets; `EPUBMetaRecord` v5 round-trip; `TextPageTypography` rejects out-of-order, overlapping, overflowing, and split-grapheme ruby ranges and attaches `CTRubyAnnotationCreateWithAttributes(..., .before, ...)`; ruby flows through `TextChapterRepresentable` → `TextChapterView` → `TextChapterRenderer` and `ReflowableTextView`. |
| **P1-9** | `ShioriCoreTests` + `ShioriTests` | Zero cross-thread `CTFrame`s; bit-exact parity between off-main `computePagination` + `@MainActor` single-page `CTFrame` reconstruction and synchronous full-chapter `TextPaginator.paginate`; 100k-char hosted `PerformanceTextLoadTests` completes with `MainStallProbe.maxGapMilliseconds < 1000 ms` (target < 150 ms) and zero retain leaks; cancellation during typography & framing; idempotent waiter release; `.pending` slot preserves queued steps and cursor without skipping chapters; `ReaderJumpRequest` jumps within same chapter in Paged & Webtoon (fixing horizontal reset to 0); exact `pageIndex(forProgress:)` bookmark matching (no `1e-5` tolerance). |
| **P2-1** | `ShioriCoreTests` | 64 MiB extraction cap enforced in `EPUBDocument.extractData`, `EPUBParser+CoverExtraction`, and `EPUBCompressor`; `maxConcurrentDownloads` (3) and `maxConcurrentProcessing` (1) bounded separately; queued books protected from reconciliation hiding; `DownloadProcessingJob` records `.original` on fallback; `LibraryStore+Optimization` retains previous `optimizedQuality` when file is not replaced. |
| **P2-2** | `ShioriCoreTests` | Real on-disk Simulator migration tests upgrading BOTH unversioned **5-entity (`HEAD`)** and **6-entity** SQLite stores via `ShioriPersistenceSchema.makeContainer(url:)`, verifying 100% data survival + new `chapterProgress` persistence; memory-warning notification evicts `CoverImageCache` memory, `EPUBParser` document cache, `ImageProcessor` cache, and `TextPaginationCache`. |
| **P2-3** | `ShioriCoreTests` + `ShioriTests` | New `ReaderSettings()` defaults to `.system` while serialized `.maple` decodes as `.maple`; `ReadingProgressMath.displayPercent` clamps incomplete `0.9999` to `99`; `ReaderHUDTopBar` suppresses duplicate chapter subtitle; `ShioriLayout.thumbnailColumnCount` scales on iPad. |
| **P2-4** | `ShioriCoreTests` | `CatalogStore.nextVolume(after:)` returns volume $N+1$ in series order and `nil` on final volume. |
