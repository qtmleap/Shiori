@testable import ShioriCore
import SwiftData
import XCTest

/// Nothing stored may get lost or leave the device just because this version does not show or understand it.
@MainActor
final class PersistenceIntegrityTests: LibrarySandboxTestCase {
    private struct LegacyLibraryFile: Encodable {
        var books: [MangaItem]
        var bookmarks: [ShioriBookmark] = []
        var history: [ReadingHistoryEntry] = []
        var shelves: [CustomShelf] = CustomShelf.defaultShelves
        var settings = ReaderSettings()
        var didSeedSamples = true
    }

    private static let entryCount = 150

    /// Most recent first, one per book.
    private static let history: [ReadingHistoryEntry] = (0 ..< entryCount).map { index in
        ReadingHistoryEntry(
            id: "entry-\(index)",
            bookId: "book-\(index)",
            bookTitle: "Book \(index)",
            pageIndex: index,
            totalPages: 200,
            readAt: Date(timeIntervalSinceReferenceDate: 700_000_000 - Double(index) * 60),
        )
    }

    private func write(_ legacy: LegacyLibraryFile, to sandbox: LibrarySandbox) throws {
        try JSONEncoder().encode(legacy).write(to: sandbox.legacyURL)
    }

    // MARK: - History

    func testHistoryReplacementPreservesMoreThan120EntriesAcrossColdReopen() async throws {
        XCTAssertGreaterThan(Self.entryCount, ReadingStateStore.historyLimit, "precondition")
        try await assertWriterKeepsWholeHistory()
        try assertDataStoreKeepsWholeHistory()
        try await assertLegacyMigrationKeepsWholeHistory()
    }

    private func assertWriterKeepsWholeHistory() async throws {
        let sandbox = try makeSandbox()
        do {
            let writer = try ShioriPersistenceWriter(container: ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
            writer.enqueue { $0.replaceHistory(Self.history) }
            try await writer.flush()
        }
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.history, Self.history, "ShioriPersistenceWriter")
    }

    private func assertDataStoreKeepsWholeHistory() throws {
        let sandbox = try makeSandbox()
        do {
            try ShioriSwiftDataStore(url: sandbox.storeURL).replaceHistory(Self.history)
        }
        let stored = try ShioriSwiftDataStore(url: sandbox.storeURL).fetchAllHistory()
        XCTAssertEqual(stored, Self.history, "ShioriSwiftDataStore")
    }

    private func assertLegacyMigrationKeepsWholeHistory() async throws {
        let sandbox = try makeSandbox()
        let books = Self.history.map { MangaItem(id: $0.bookId, title: $0.bookTitle, totalPages: 200) }
        try write(LegacyLibraryFile(books: books, history: Self.history), to: sandbox)
        let visible = Array(Self.history.prefix(ReadingStateStore.historyLimit))

        let first = await sandbox.launchAndLoad()
        await first.flushPendingWrites()
        XCTAssertEqual(first.books.count, Self.entryCount)
        XCTAssertEqual(first.readingState.history, visible)
        let migrated = try await sandbox.persisted()
        XCTAssertEqual(migrated.history, Self.history, "legacy migration")

        let second = await sandbox.launchAndLoad()
        await second.flushPendingWrites()
        XCTAssertEqual(second.readingState.history.count, ReadingStateStore.historyLimit)
        XCTAssertEqual(second.readingState.history, visible)
        let restarted = try await sandbox.persisted()
        XCTAssertEqual(restarted.history, Self.history, "cold restart")
    }

    // MARK: - Unknown sources

    func testUnknownSourceRawIsQuarantinedAndPreservedOnDisk() async throws {
        let sandbox = try makeSandbox()
        let local = MangaItem(id: "local-1", title: "Local")
        let remote = Self.row("1", user: "alice")
        try insertRows([local, remote], unknown: MangaItem(id: "opds-1", title: "Remote", currentPage: 7), in: sandbox)

        let snapshot = try await sandbox.persisted()
        XCTAssertEqual(Set(snapshot.books.map(\.id)), [local.id, remote.id])
        XCTAssertEqual(snapshot.skippedBookCount, 1)
        XCTAssertEqual(snapshot.skippedBookIds, ["opds-1"])
        let fetched = try ShioriSwiftDataStore(url: sandbox.storeURL).fetchAllBooks()
        XCTAssertEqual(Set(fetched.map(\.id)), [local.id, remote.id])

        let store = await sandbox.launchAndLoad()
        XCTAssertFalse(store.persistenceLoadFailed)
        XCTAssertEqual(store.skippedPersistedBookCount, 1)
        XCTAssertEqual(store.skippedPersistedBookIds, ["opds-1"])
        XCTAssertEqual(Set(store.allKnownBooks.map(\.id)), [local.id, remote.id])
        signIn(store, "alice")
        XCTAssertEqual(Set(store.books.map(\.id)), [local.id, remote.id])
        store.toggleFavorite(bookId: local.id)
        await store.flushPendingWrites()
        XCTAssertNil(store.persistenceWriteError)

        let rows = try storedRows(in: sandbox)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first { $0.id == local.id }?.isFavorite, true, "precondition: the launch wrote to the store")
        try assertUnknownRowIsIntact(rows)
    }

    func testStoreWithOnlyUnknownSourcesNeverImportsLegacyLibrary() async throws {
        let sandbox = try makeSandbox()
        try insertRows([], unknown: MangaItem(id: "opds-1", title: "Remote", currentPage: 7), in: sandbox)
        try write(LegacyLibraryFile(books: [MangaItem(id: "legacy-1", title: "Legacy")]), to: sandbox)

        for launch in ["first launch", "second launch"] {
            let store = await sandbox.launchAndLoad()
            await store.flushPendingWrites()
            XCTAssertTrue(store.books.isEmpty, "\(launch): the legacy JSON was imported again")
            XCTAssertEqual(store.skippedPersistedBookCount, 1, launch)
            let rows = try storedRows(in: sandbox)
            XCTAssertEqual(rows.count, 1, launch)
            try assertUnknownRowIsIntact(rows)
        }
    }

    /// The server lists the quarantined book too, under the very ID its row has.
    func testQuarantinedJellyfinBookAndItsUnsentEditSurviveSignInFlushAndReconciliation() async throws {
        let sandbox = try makeSandbox()
        let server = MockJellyfinServer(items: ["1": .init(), "2": .init()])
        addTeardownBlock { server.stop() }
        let scope = Self.scope("alice", url: server.url)
        let (quarantinedId, knownId) = (scope.canonicalBookId(forItemId: "1"), scope.canonicalBookId(forItemId: "2"))
        func book(_ id: String, _ itemId: String, title: String, page: Int) -> MangaItem {
            MangaItem(
                id: id, title: title, source: .jellyfin, jellyfinItemId: itemId, serverURL: server.url, currentPage: page,
                totalPages: 100, jellyfinServerId: "srv-1", jellyfinUserId: "alice",
            )
        }
        func edit(_ bookId: String, _ itemId: String) -> PendingRemoteMutation {
            PendingRemoteMutation(
                key: .init(serverId: "srv-1", userId: "alice", bookId: bookId, field: .favorite),
                jellyfinItemId: itemId,
                generation: 3,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                favoriteValue: true,
            )
        }
        let quarantinedEdit = edit(quarantinedId, "1")
        try insertRows(
            [book(knownId, "2", title: "Known", page: 0)],
            unknown: book(quarantinedId, "1", title: "Remote", page: 7),
            in: sandbox,
        )
        try await sandbox.seed(.init(pendingMutations: [quarantinedEdit, edit(knownId, "2")]))

        let store = await sandbox.launchAndLoad()
        XCTAssertEqual(store.skippedPersistedBookIds, [quarantinedId])
        signIn(store, "alice", url: server.url)
        await store.flushPendingRemoteMutations()
        guard case let .completed(summary) = await store.reconcileJellyfinLibrary() else {
            return XCTFail("sync failed: \(String(describing: store.lastJellyfinSyncOutcome))")
        }
        await store.flushPendingWrites()

        XCTAssertEqual(summary.remoteCount, 2, "precondition: the server lists the quarantined book")
        XCTAssertEqual(summary.inserted, 0)
        XCTAssertNil(store.persistenceWriteError)
        XCTAssertEqual(store.allKnownBooks.map(\.id), [knownId])
        XCTAssertEqual(server.writes.map(\.itemId), ["2"], "precondition: edits of known books are sent")
        XCTAssertFalse(server.calls.contains { $0.itemId == "1" }, "a request was sent for the quarantined book")
        XCTAssertEqual(server.item("1")?.isFavorite, false)
        XCTAssertEqual(store.pendingRemoteMutations[quarantinedEdit.key], quarantinedEdit)

        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.pendingMutations, [quarantinedEdit])
        XCTAssertEqual(stored.skippedBookIds, [quarantinedId])
        let rows = try storedRows(in: sandbox)
        XCTAssertEqual(rows.count, 2)
        try assertUnknownRowIsIntact(rows, id: quarantinedId)
    }

    /// Small batches look up each row, larger ones (more than 24 books) read the whole table first.
    func testBookUpsertNeverOverwritesUnknownSourceRow() throws {
        for knownCount in [0, 30] {
            let sandbox = try makeSandbox()
            let stored = (0 ..< knownCount).map { MangaItem(id: "local-\($0)", title: "Old") }
            try insertRows(stored, unknown: MangaItem(id: "opds-1", title: "Remote", currentPage: 7), in: sandbox)
            let updates = stored.map { MangaItem(id: $0.id, title: "New", dateAdded: $0.dateAdded) }
            let overwrite = MangaItem(id: "opds-1", title: "Overwritten", currentPage: 1, isFavorite: true)

            let context = try ModelContext(ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
            let changed = try ShioriBookWriter.upsert([overwrite] + updates, in: context)
            try context.save()

            XCTAssertEqual(changed, knownCount, "\(knownCount) known books")
            let rows = try storedRows(in: sandbox)
            XCTAssertEqual(rows.count, knownCount + 1)
            XCTAssertEqual(rows.count { $0.title == "New" }, knownCount, "known rows are still updated")
            try assertUnknownRowIsIntact(rows)
        }
    }

    /// Plain values of one stored row, so no model object outlives its context.
    private struct StoredRow {
        var id: String
        var sourceRaw: String
        var title: String
        var currentPage: Int
        var isFavorite: Bool
    }

    /// Stores `known` as they are and `unknown` as if a newer version had added its source.
    private func insertRows(_ known: [MangaItem], unknown: MangaItem, in sandbox: LibrarySandbox) throws {
        let context = try ModelContext(ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
        for item in known {
            context.insert(CachedBookEntity(from: item))
        }
        let entity = CachedBookEntity(from: unknown)
        entity.sourceRaw = "opds"
        context.insert(entity)
        try context.save()
    }

    private func storedRows(in sandbox: LibrarySandbox) throws -> [StoredRow] {
        let context = try ModelContext(ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
        return try context.fetch(FetchDescriptor<CachedBookEntity>()).map {
            StoredRow(
                id: $0.id,
                sourceRaw: $0.sourceRaw,
                title: $0.title,
                currentPage: $0.currentPage,
                isFavorite: $0.isFavorite,
            )
        }
    }

    private func assertUnknownRowIsIntact(
        _ rows: [StoredRow],
        id: String = "opds-1",
        file: StaticString = #filePath,
        line: UInt = #line,
    ) throws {
        let row = try XCTUnwrap(rows.first { $0.id == id }, "the row was deleted", file: file, line: line)
        XCTAssertEqual(row.sourceRaw, "opds", file: file, line: line)
        XCTAssertEqual(row.title, "Remote", file: file, line: line)
        XCTAssertEqual(row.currentPage, 7, file: file, line: line)
        XCTAssertFalse(row.isFavorite, file: file, line: line)
    }

    // MARK: - CloudKit

    func testAllModelConfigurationsDisableCloudKit() throws {
        let sandbox = try makeSandbox()
        let schema = ShioriPersistenceSchema.schema
        let name = PersistenceStoreSpec.storeName
        let expectations: [(spec: PersistenceStoreSpec, expected: ModelConfiguration)] = [
            (.inMemory, ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)),
            (
                .customURL(sandbox.storeURL),
                ModelConfiguration(name, schema: schema, url: sandbox.storeURL, cloudKitDatabase: .none),
            ),
            (
                .appDefault,
                ModelConfiguration(name, schema: schema, isStoredInMemoryOnly: false, cloudKitDatabase: .none),
            ),
        ]
        for (spec, expected) in expectations {
            let configuration = ShioriPersistenceSchema.makeConfiguration(spec: spec)
            XCTAssertEqual(configuration, expected, "\(spec)")
            XCTAssertEqual(configuration.url, expected.url, "\(spec)")
            XCTAssertEqual(configuration.isStoredInMemoryOnly, expected.isStoredInMemoryOnly, "\(spec)")
            assertCloudKitIsDisabled(configuration, "\(spec)")
        }

        let container = try ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL)
        XCTAssertEqual(container.configurations.count, 1)
        let opened = try XCTUnwrap(container.configurations.first)
        XCTAssertEqual(opened.url, sandbox.storeURL)
        assertCloudKitIsDisabled(opened, "open container")
    }

    /// `ModelConfiguration`'s `==` ignores `cloudKitDatabase`, and `cloudKitContainerIdentifier` is also `nil` for
    /// `.automatic` without an entitlement. Only the setting itself, which is not `Equatable`, tells the two apart.
    private func assertCloudKitIsDisabled(
        _ configuration: ModelConfiguration,
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        func describe(_ database: ModelConfiguration.CloudKitDatabase) -> String {
            String(reflecting: database)
        }
        XCTAssertNotEqual(describe(.none), describe(.automatic), "the comparison proves nothing", file: file, line: line)
        XCTAssertEqual(describe(configuration.cloudKitDatabase), describe(.none), message, file: file, line: line)
        XCTAssertNil(configuration.cloudKitContainerIdentifier, message, file: file, line: line)
    }
}
