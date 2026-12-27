import Foundation
import Observation

/// Catalog metadata, O(1) indexes and stale-while-revalidate derived groupings.
///
/// Observation model:
/// - `revision` changes when the visible *contents* of the book list change (catalog metadata, add/remove,
///   shelf membership, unread/completed/favorite status flips). `books` / `book(id:)` / filters subscribe to it.
///   Pure progress updates (page turns, `lastReadDate`, `totalPages`, local file fields, per-book reader options)
///   are written into the storage silently and published only via `BookReadingState`.
/// - `catalogGeneration` changes when derived groupings must be recomputed. Derived accessors keep returning the
///   previous `snapshot` (stale-while-revalidate) while a 150 ms debounced background pass recomputes it.
@Observable
@MainActor
public final class CatalogStore {
    // MARK: Observable State

    /// Bumped on any visible change to the book list (see type docs).
    public private(set) var revision: Int = 0
    /// Bumped on changes that affect derived groupings; `snapshot.generation` catches up asynchronously.
    public private(set) var catalogGeneration: Int = 0
    /// Last computed derived groupings (may lag `catalogGeneration` briefly).
    public private(set) var snapshot: CatalogDerivedSnapshot = .empty.withGeneration(0)
    /// `true` while a background derivation pass is pending or running.
    public private(set) var isRevalidating: Bool = false
    /// `true` once persisted books have been loaded at launch.
    public internal(set) var isLoaded: Bool = false

    public internal(set) var shelves: [CustomShelf] = CustomShelf.defaultShelves
    public internal(set) var isSyncingJellyfin: Bool = false
    public internal(set) var lastSyncMessage: String?
    /// The library is out of date. `false` when only local edits were not sent (`JellyfinSyncOutcome.partialSyncFailure`).
    public internal(set) var lastSyncFailed: Bool = false

    // MARK: Storage (not observed directly)

    @ObservationIgnored private var storage: [MangaItem] = []
    @ObservationIgnored private var indexById: [String: Int] = [:]
    /// Live ID → item map maintained alongside `storage` (true O(1) `booksById`).
    @ObservationIgnored private var itemsById: [String: MangaItem] = [:]
    @ObservationIgnored private(set) var derivedById: [String: BookDerived] = [:]
    @ObservationIgnored private(set) var revalidateTask: Task<Void, Never>?
    @ObservationIgnored private var cachedRandom: RandomCacheEntry?
    @ObservationIgnored private var cachedOverflow: [String: (generation: Int, groups: [MangaSeriesGroup])] = [:]
    /// Debounce before a background derivation pass starts.
    @ObservationIgnored public var revalidateDebounce: TimeInterval = 0.15

    /// Test seam: suspends a finished background pass before its result is checked and applied.
    @ObservationIgnored var didComputeSnapshot: @MainActor (_ generation: Int) async -> Void = { _ in }

    public init() {}

    // MARK: Book Access

    /// All books (live values). Subscribes the caller to `revision`.
    public var books: [MangaItem] {
        _ = revision
        return storage
    }

    public var isEmpty: Bool {
        _ = revision
        return storage.isEmpty
    }

    public var count: Int {
        _ = revision
        return storage.count
    }

    /// O(1) live lookup. Always returns current reading progress (unlike snapshot group copies).
    public func book(id: String) -> MangaItem? {
        _ = revision
        return itemsById[id]
    }

    /// O(k) live lookup preserving the given order; unknown IDs are skipped.
    public func books(ids: [String]) -> [MangaItem] {
        _ = revision
        return ids.compactMap { itemsById[$0] }
    }

    /// Live ID → item dictionary (maintained incrementally; returning it is O(1) copy-on-write).
    public var booksById: [String: MangaItem] {
        _ = revision
        return itemsById
    }

    /// Returns the live copy of `book` (falls back to `book` when it is no longer in the catalog).
    public func live(_ item: MangaItem) -> MangaItem {
        book(id: item.id) ?? item
    }

    /// Pre-computed derived keys for a catalog book (computed on demand for unknown books).
    public func derived(for book: MangaItem) -> BookDerived {
        if let cached = derivedById[book.id], let stored = peek(id: book.id), stored.hasSameCatalogFields(as: book) {
            return cached
        }
        return BookDerived(book: book)
    }

    public func derived(forBookId id: String) -> BookDerived? {
        derivedById[id]
    }

    // MARK: Derived Groupings (stale-while-revalidate, O(1))

    public var allSeriesGroups: [MangaSeriesGroup] { snapshot.allSeriesGroups }
    public var allAuthorGroups: [MangaSeriesGroup] { snapshot.allAuthorGroups }
    public var discoverAuthorGroups: [MangaSeriesGroup] { snapshot.discoverAuthorGroups }
    public var discoverTitleGroups: [MangaSeriesGroup] { snapshot.discoverTitleGroups }
    public var seriesIndex: [String: [String]] { snapshot.seriesIndex }
    public var authorIndex: [String: [String]] { snapshot.authorIndex }

    /// O(1) prefix of the pre-computed top-60 list for `limit <= 60`.
    public func recentlyAddedSeries(limit: Int = 12) -> [MangaSeriesGroup] {
        let snap = snapshot
        if limit <= CatalogComputation.prewarmLimit {
            return Array(snap.recentlyAdded.prefix(limit))
        }
        return overflow(key: "recent-\(limit)", generation: snap.generation) {
            CatalogComputation.recentlyAdded(from: snap.allSeriesGroups, limit: limit)
        }
    }

    /// O(1) prefix of the pre-computed top-60 list for `limit <= 60`.
    public func recommendedSeries(limit: Int = 12) -> [MangaSeriesGroup] {
        let snap = snapshot
        if limit <= CatalogComputation.prewarmLimit {
            return Array(snap.recommended.prefix(limit))
        }
        let books = storage
        let derived = derivedById
        return overflow(key: "recommended-\(limit)", generation: snap.generation) {
            CatalogComputation.recommended(from: books, allGroups: snap.allSeriesGroups, derived: derived, limit: limit)
        }
    }

    /// Deterministic shuffle of `allSeriesGroups` (cached per seed / limit / generation).
    public func randomSeries(seed: UInt64, limit: Int = 12) -> [MangaSeriesGroup] {
        let snap = snapshot
        if let cached = cachedRandom, cached.seed == seed, cached.limit == limit, cached.generation == snap.generation {
            return cached.groups
        }
        let result = CatalogComputation.randomSeries(from: snap.allSeriesGroups, seed: seed, limit: limit)
        cachedRandom = RandomCacheEntry(seed: seed, limit: limit, generation: snap.generation, groups: result)
        return result
    }

    /// Live books of a series (by series display name), in volume order. O(k).
    public func seriesBooks(named name: String) -> [MangaItem] {
        books(ids: snapshot.seriesIndex[name] ?? [])
    }

    /// Live books of an author (display name or any spelling), in title order. O(k).
    /// Pass the localized unknown-author label (`ShioriL10n.text("作者不明")`) for books without an author.
    public func authorBooks(named name: String) -> [MangaItem] {
        let unknownAuthor = ShioriL10n.text("作者不明")
        let key = name == unknownAuthor ? CatalogComputation.unknownAuthorIndexKey : MangaItem.authorGroupingKey(for: name)
        return books(ids: snapshot.authorIndex[key] ?? [])
    }

    private func overflow(key: String, generation: Int, compute: () -> [MangaSeriesGroup]) -> [MangaSeriesGroup] {
        if let cached = cachedOverflow[key], cached.generation == generation { return cached.groups }
        let result = compute()
        cachedOverflow[key] = (generation, result)
        return result
    }

    // MARK: Revalidation

    /// Schedules a debounced background derivation pass (the current snapshot keeps being served meanwhile).
    public func scheduleRevalidate() {
        revalidateTask?.cancel()
        isRevalidating = true
        let delay = revalidateDebounce
        revalidateTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            await performRevalidate()
        }
    }

    func cancelRevalidation() {
        revalidateTask?.cancel()
        revalidateTask = nil
        isRevalidating = false
    }

    private func performRevalidate() async {
        let generation = catalogGeneration
        let books = storage
        let derived = derivedById
        let unknownAuthor = ShioriL10n.text("作者不明")
        let computed = await Task.detached(priority: .utility) {
            CatalogComputation.buildSnapshot(
                books: books,
                derived: derived,
                unknownAuthor: unknownAuthor,
                generation: generation,
            )
        }.value
        await didComputeSnapshot(generation)
        guard !Task.isCancelled, generation == catalogGeneration else { return }
        applySnapshot(computed)
        revalidateTask = nil
        isRevalidating = false
    }

    private func applySnapshot(_ computed: CatalogDerivedSnapshot) {
        snapshot = computed
        cachedRandom = nil
        cachedOverflow.removeAll()
    }

    /// Synchronously recomputes derived groupings on the calling (main) thread. Intended for tests and
    /// one-off maintenance only — app code should rely on the automatic background revalidation.
    public func rebuildDerivedCachesNow() {
        cancelRevalidation()
        let computed = CatalogComputation.buildSnapshot(
            books: storage,
            derived: derivedById,
            unknownAuthor: ShioriL10n.text("作者不明"),
            generation: catalogGeneration,
        )
        applySnapshot(computed)
    }

    /// Suspends until `snapshot` reflects the current `catalogGeneration`.
    public func waitForDerivedCaches() async {
        while snapshot.generation != catalogGeneration || revalidateTask != nil {
            if let task = revalidateTask {
                await task.value
                if revalidateTask == task { revalidateTask = nil }
            } else {
                scheduleRevalidate()
            }
        }
    }

    // MARK: Mutation (module-internal; use `LibraryStore` from app code)

    /// Marks derived groupings stale (generation bump + debounced background recompute).
    func invalidateDerived() {
        catalogGeneration &+= 1
        revision &+= 1
        scheduleRevalidate()
    }

    /// Publishes a list-visible change that does not affect derived groupings (e.g. shelf membership).
    func bumpRevision() {
        revision &+= 1
    }

    /// Replaces the whole catalog.
    /// - Parameters:
    ///   - derived: Pre-computed keys (e.g. from a background load). When `nil`, previous keys are reused only for
    ///     books whose catalog fields are unchanged; everything else is recomputed.
    ///   - snapshot: A snapshot pre-computed for exactly `books` (applied immediately, no revalidation pass).
    func replaceAll(
        _ books: [MangaItem],
        derived: [String: BookDerived]? = nil,
        snapshot precomputed: CatalogDerivedSnapshot? = nil,
        rebuildSynchronously: Bool = false,
    ) {
        let previousItems = itemsById
        let previousDerived = derivedById
        storage = books
        reindex()
        if let derived {
            derivedById = derived
        } else {
            var map: [String: BookDerived] = [:]
            map.reserveCapacity(books.count)
            for book in books {
                if let old = previousItems[book.id], let cached = previousDerived[book.id], old.hasSameCatalogFields(as: book) {
                    map[book.id] = cached
                } else {
                    map[book.id] = BookDerived(book: book)
                }
            }
            derivedById = map
        }
        catalogGeneration &+= 1
        revision &+= 1
        if let precomputed {
            cancelRevalidation()
            applySnapshot(precomputed.withGeneration(catalogGeneration))
        } else if rebuildSynchronously {
            rebuildDerivedCachesNow()
        } else {
            scheduleRevalidate()
        }
    }

    private func reindex() {
        var map: [String: Int] = [:]
        var items: [String: MangaItem] = [:]
        map.reserveCapacity(storage.count)
        items.reserveCapacity(storage.count)
        for (i, book) in storage.enumerated() {
            map[book.id] = i
            items[book.id] = book
        }
        indexById = map
        itemsById = items
    }

    func contains(id: String) -> Bool { indexById[id] != nil }

    /// Raw storage read without observation (internal bookkeeping).
    func peek(id: String) -> MangaItem? { itemsById[id] }

    func peekAll() -> [MangaItem] { storage }

    func insert(_ items: [MangaItem], atFront: Bool) {
        insert(items.map { ($0, nil) }, atFront: atFront)
    }

    /// Inserts new books in the given order, skipping known IDs. Reindexes and invalidates the derived groupings only once.
    func insert(_ newBooks: [(book: MangaItem, derived: BookDerived?)], atFront: Bool) {
        guard !newBooks.isEmpty else { return }
        var appended: [MangaItem] = []
        var newIds = Set<String>()
        for entry in newBooks where indexById[entry.book.id] == nil && newIds.insert(entry.book.id).inserted {
            appended.append(entry.book)
            derivedById[entry.book.id] = entry.derived ?? BookDerived(book: entry.book)
        }
        guard !appended.isEmpty else { return }
        if atFront {
            storage.insert(contentsOf: appended, at: 0)
            reindex()
        } else {
            let start = storage.count
            storage.append(contentsOf: appended)
            for (offset, book) in appended.enumerated() {
                indexById[book.id] = start + offset
                itemsById[book.id] = book
            }
        }
        invalidateDerived()
    }

    /// Removes books. Derived groupings are invalidated.
    func remove(ids: Set<String>) {
        guard !ids.isEmpty, ids.contains(where: { indexById[$0] != nil }) else { return }
        storage.removeAll { ids.contains($0.id) }
        for id in ids { derivedById.removeValue(forKey: id) }
        reindex()
        invalidateDerived()
    }

    enum ChangeImpact: Comparable {
        case none
        /// Stored silently; only `BookReadingState` publishes (page turns, file fields, reader options).
        case silent
        /// List-visible but grouping-neutral (shelf membership).
        case listOnly
        /// Status flip or catalog metadata change: derived groupings recomputed.
        case derived
    }

    /// Mutates one book in place and classifies the change. Returns the updated item and its impact.
    @discardableResult
    func update(id: String, derived precomputed: BookDerived? = nil,
                _ mutate: (inout MangaItem) -> Void) -> (book: MangaItem, impact: ChangeImpact)?
    {
        guard let idx = indexById[id] else { return nil }
        let before = storage[idx]
        var after = before
        mutate(&after)
        guard after != before else { return (after, .none) }
        storage[idx] = after
        itemsById[id] = after

        let impact: ChangeImpact
        if !after.hasSameCatalogFields(as: before) {
            derivedById[id] = precomputed ?? BookDerived(book: after)
            impact = .derived
        } else if !after.hasSameReadingStatus(as: before) {
            impact = .derived
        } else if after.shelfIds != before.shelfIds {
            impact = .listOnly
        } else {
            impact = .silent
        }
        return (after, impact)
    }

    /// Publishes the aggregated impact of one or more `update` calls.
    func publish(_ impact: ChangeImpact) {
        switch impact {
            case .none, .silent: break
            case .listOnly: bumpRevision()
            case .derived: invalidateDerived()
        }
    }
}
