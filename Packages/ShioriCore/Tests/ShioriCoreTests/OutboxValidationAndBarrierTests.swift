@testable import ShioriCore
import SwiftData
import XCTest

extension PendingRemoteMutationEntity {
    /// Keeps a damaged identity column the only thing wrong with the row.
    fileprivate func matchStorageKeyToColumns() {
        storageKey = [serverId, userId, bookId, fieldRaw].joined(separator: "\u{1F}")
    }
}

extension PendingRemoteMutation {
    /// "Mark as unread" as the app records it, unless an argument contradicts it.
    fileprivate func markedUnread(
        page: Int = 0,
        chapterProgress: Double = 0,
        isCompleted: Bool = false,
        lastReadDate: Date? = nil,
    ) -> PendingRemoteMutation {
        var mutation = self
        mutation.progressAction = .markUnplayed
        mutation.currentPage = page
        mutation.chapterProgress = chapterProgress
        mutation.isCompleted = isCompleted
        mutation.lastReadDate = lastReadDate
        return mutation
    }
}

/// Damaged outbox rows are never sent, and nothing is sent before it is on disk, not even after a database reset.
@MainActor
final class OutboxValidationAndBarrierTests: LibrarySandboxTestCase {
    /// One way to damage an otherwise valid row.
    private struct Corruption {
        let name: String
        let field: RemoteMutationField
        let apply: (PendingRemoteMutationEntity) -> Void

        init(_ name: String, _ field: RemoteMutationField, _ apply: @escaping (PendingRemoteMutationEntity) -> Void) {
            self.name = name
            self.field = field
            self.apply = apply
        }
    }

    /// `NaN` is missing here because SQLite stores it as `NULL`; see `testValidatedPayloadAcceptsOnlyCompleteMutations`.
    private static let corruptions = [
        Corruption("favorite without value", .favorite) { $0.favoriteValue = nil },
        Corruption("unknown field", .favorite) { $0.fieldRaw = "rating" },
        Corruption("no action", .progress) { $0.progressActionRaw = nil },
        Corruption("unknown action", .progress) { $0.progressActionRaw = "teleport" },
        Corruption("no page", .progress) { $0.currentPage = nil },
        Corruption("negative page", .progress) { $0.currentPage = -1 },
        Corruption("no page count", .progress) { $0.totalPages = nil },
        Corruption("negative page count", .progress) { $0.totalPages = -1 },
        Corruption("no completion", .progress) { $0.isCompleted = nil },
        Corruption("infinite chapter progress", .progress) { $0.chapterProgress = .infinity },
        Corruption("chapter progress above 1", .progress) { $0.chapterProgress = 1.5 },
        Corruption("blank file extension", .progress) { $0.fileExtension = " " },
        Corruption("completed, but not completed", .progress) {
            ($0.progressActionRaw, $0.isCompleted) = ("markCompleted", false)
        },
        Corruption("no server", .favorite) {
            $0.serverId = ""
            $0.matchStorageKeyToColumns()
        },
        Corruption("blank user", .favorite) {
            $0.userId = " \n"
            $0.matchStorageKeyToColumns()
        },
        Corruption("no book", .favorite) {
            $0.bookId = ""
            $0.matchStorageKeyToColumns()
        },
        Corruption("no item", .favorite) { $0.jellyfinItemId = "" },
        Corruption("generation 0", .favorite) { $0.generation = 0 },
        Corruption("storage key of another row", .favorite) { $0.storageKey = "srv-1\u{1F}alice\u{1F}other\u{1F}favorite" },
    ] + contradictoryUnread.map { name, contradict in
        Corruption(name, .progress) { row in row.toMutation().map(contradict).map(row.update(from:)) }
    }

    private static let contradictoryUnread: [(name: String, contradict: (PendingRemoteMutation) -> PendingRemoteMutation)] = [
        ("unread, but completed", { $0.markedUnread(isCompleted: true) }),
        ("unread, but on a page", { $0.markedUnread(page: 12) }),
        ("unread, but within a chapter", { $0.markedUnread(chapterProgress: 0.25) }),
        ("unread, but with a read date", { $0.markedUnread(lastReadDate: Date(timeIntervalSince1970: 1_700_000_000)) }),
    ]

    private static func mutation(_ itemId: String, _ field: RemoteMutationField) -> PendingRemoteMutation {
        let isProgress = field == .progress
        return PendingRemoteMutation(
            key: .init(serverId: "srv-1", userId: "alice", bookId: "jf-\(itemId)", field: field),
            jellyfinItemId: itemId,
            generation: 1,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            favoriteValue: isProgress ? nil : true,
            progressAction: isProgress ? .updatePosition : nil,
            currentPage: isProgress ? 3 : nil,
            totalPages: isProgress ? 100 : nil,
            chapterProgress: isProgress ? 0.5 : nil,
            isCompleted: isProgress ? false : nil,
        )
    }

    private func makeServer(_ itemIds: [String]) -> MockJellyfinServer {
        let server = MockJellyfinServer(items: Dictionary(uniqueKeysWithValues: itemIds.map { ($0, .init()) }))
        addTeardownBlock { server.stop() }
        return server
    }

    private func storedKeys(_ sandbox: LibrarySandbox) throws -> Set<String> {
        let context = try ModelContext(ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
        return try Set(context.fetch(FetchDescriptor<PendingRemoteMutationEntity>()).map(\.storageKey))
    }

    // MARK: Damaged Rows

    func testCorruptOutboxRowsFailClosedAndNeverDispatchRemoteMutations() async throws {
        let sandbox = try makeSandbox()
        let corruptIds = Self.corruptions.indices.map { "bad-\($0)" }
        // Every damaged row belongs to a book and an item that exist, so only its validation can hold it back.
        let server = makeServer(["valid"] + corruptIds)
        try await sandbox.seed(.init(
            books: (["valid"] + corruptIds).map { Self.row($0, user: "alice", url: server.url) },
            pendingMutations: [Self.mutation("valid", .favorite)],
        ))
        var corruptKeys: Set<String> = []
        do {
            let context = try ModelContext(ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
            for (itemId, corruption) in zip(corruptIds, Self.corruptions) {
                let entity = PendingRemoteMutationEntity(from: Self.mutation(itemId, corruption.field))
                XCTAssertNotNil(entity.toMutation(), "\(corruption.name): valid until damaged")
                corruption.apply(entity)
                XCTAssertNil(entity.toMutation(), corruption.name)
                corruptKeys.insert(entity.storageKey)
                context.insert(entity)
            }
            try context.save()
        }
        let validKey = Self.mutation("valid", .favorite).key

        let snapshot = try await sandbox.persisted()
        XCTAssertEqual(snapshot.pendingMutations.map(\.key), [validKey])
        XCTAssertEqual(snapshot.skippedPendingMutationCount, Self.corruptions.count)
        XCTAssertEqual(try storedKeys(sandbox), corruptKeys.union([validKey.storageKey]), "reading deletes nothing")

        let store = await sandbox.launchAndLoad()
        XCTAssertEqual(Array(store.pendingRemoteMutations.keys), [validKey])
        XCTAssertEqual(store.skippedPersistedOutboxCount, Self.corruptions.count)
        signIn(store, "alice", url: server.url)
        let result = await store.flushPendingRemoteMutations(checkServerRecency: true)
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, succeeded: 1))
        XCTAssertEqual(server.calls.map(\.itemId), ["valid"])
        XCTAssertEqual(server.item("valid")?.isFavorite, true)
        await store.flushPendingWrites()
        XCTAssertEqual(try storedKeys(sandbox), corruptKeys, "only the confirmed row is gone")

        try await assertDamagedEditInMemoryIsRejected(store, server)
    }

    /// Damage that did not come from the database must not get past the last check before the network either.
    private func assertDamagedEditInMemoryIsRejected(_ store: LibraryStore, _ server: MockJellyfinServer) async throws {
        let valid = Self.mutation("valid", .progress)
        var withoutPage = valid
        withoutPage.currentPage = nil
        let cases = [("no page", withoutPage)] + Self.contradictoryUnread.map { ($0.name, $0.contradict(valid)) }
        let callCount = server.calls.count
        for (index, (name, mutation)) in cases.enumerated() {
            var damaged = mutation
            // A new edit each time, or the previous rejection would hold it back.
            damaged.generation = Int64(index + 1)
            store.pendingRemoteMutations[damaged.key] = damaged

            // Would ask the server for its state first.
            let result = await store.flushPendingRemoteMutations(checkServerRecency: true)

            XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, failed: 1), name)
            let rejected = try XCTUnwrap(store.rejectedMutations[damaged.key], name)
            XCTAssertEqual(rejected.generation, damaged.generation, name)
            XCTAssertFalse(rejected.message.isEmpty, name)
            XCTAssertEqual(store.pendingRemoteMutations[damaged.key], damaged, "\(name): kept, but not sent")
            XCTAssertNil(store.outboxBackoffTask, name)
            let second = await store.flushPendingRemoteMutations(checkServerRecency: true)
            XCTAssertEqual(second, RemoteOutboxFlushResult(), "\(name): rejected for good")
            XCTAssertEqual(server.calls.count, callCount, name)
        }
    }

    /// A confirmed row is deleted by its `storageKey`. Under a wrong one it would stay and be sent on every launch.
    func testMismatchedStorageKeyIsNeverDispatchedAcrossRestarts() async throws {
        let sandbox = try makeSandbox()
        let server = makeServer(["1", "2"])
        try await sandbox.seed(.init(books: ["1", "2"].map { Self.row($0, user: "alice", url: server.url) }))
        // One without a well-formed key, and one with the key of another book's edit.
        let wrongKeys = [RemoteMutationField.progress: "jf-1", .favorite: Self.mutation("2", .favorite).key.storageKey]
        do {
            let context = try ModelContext(ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL))
            for (field, wrongKey) in wrongKeys {
                let entity = PendingRemoteMutationEntity(from: Self.mutation("1", field))
                entity.storageKey = wrongKey
                context.insert(entity)
            }
            try context.save()
        }

        for launch in ["first launch", "second launch"] {
            let store = await sandbox.launchAndLoad()
            XCTAssertTrue(store.pendingRemoteMutations.isEmpty, launch)
            XCTAssertEqual(store.skippedPersistedOutboxCount, wrongKeys.count, launch)
            signIn(store, "alice", url: server.url)
            let result = await store.flushPendingRemoteMutations(checkServerRecency: true)
            XCTAssertEqual(result, RemoteOutboxFlushResult(), launch)
            await store.flushPendingWrites()
            XCTAssertTrue(server.calls.isEmpty, launch)
            XCTAssertEqual(try storedKeys(sandbox), Set(wrongKeys.values), "\(launch): kept on disk")
        }
    }

    func testValidatedPayloadAcceptsOnlyCompleteMutations() {
        XCTAssertEqual(Self.mutation("1", .favorite).validatedPayload, .favorite(true))
        var progress = Self.mutation("1", .progress)
        func position(chapterProgress: Double) -> PendingRemoteMutation.ValidatedPayload {
            .updatePosition(
                currentPage: 3, totalPages: 100, chapterProgress: chapterProgress, isCompleted: false, lastReadDate: nil,
                fileExtension: "epub", runTimeTicks: nil,
            )
        }
        XCTAssertEqual(progress.validatedPayload, position(chapterProgress: 0.5))
        progress.chapterProgress = nil
        XCTAssertEqual(progress.validatedPayload, position(chapterProgress: 0))
        for value in [Double.nan, .infinity, -.infinity, -0.1, 1.1] {
            progress.chapterProgress = value
            XCTAssertNil(progress.validatedPayload, "\(value)")
        }

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        (progress.progressAction, progress.isCompleted, progress.lastReadDate) = (.markCompleted, nil, date)
        XCTAssertEqual(progress.validatedPayload, .markCompleted(lastReadDate: date))
        progress.isCompleted = false
        XCTAssertNil(progress.validatedPayload)
    }

    func testMarkUnplayedMustNotCarryReadingState() {
        let progress = Self.mutation("1", .progress)
        XCTAssertEqual(progress.markedUnread().validatedPayload, .markUnplayed, "as `markAsUnread` records it")
        var sparse = progress.markedUnread()
        (sparse.currentPage, sparse.totalPages, sparse.chapterProgress, sparse.isCompleted) = (nil, nil, nil, nil)
        XCTAssertEqual(sparse.validatedPayload, .markUnplayed)
        for (name, contradict) in Self.contradictoryUnread {
            XCTAssertNil(contradict(progress).validatedPayload, name)
        }
        for value in [Double.nan, .infinity, -.infinity, -0.1] {
            XCTAssertNil(progress.markedUnread(chapterProgress: value).validatedPayload, "\(value)")
        }
        XCTAssertNil(progress.markedUnread(page: -1).validatedPayload)
    }

    // MARK: Durability After a Reset

    func testOutboxFlushWaitsForPersistenceCommitAfterCorruptedStoreReset() async throws {
        let sandbox = try makeSandbox()
        let server = makeServer(["1"])
        try Data(repeating: 0xA5, count: 8192).write(to: sandbox.storeURL)
        let store = await sandbox.launchAndLoad()
        XCTAssertTrue(store.canOfferStoreReset)
        signIn(store, "alice", url: server.url)
        store.books = [Self.row("1", user: "alice", url: server.url)]
        store.toggleFavorite(bookId: "jf-1")
        let key = Self.mutation("1", .favorite).key
        XCTAssertNotNil(store.pendingRemoteMutations[key])
        XCTAssertNil(store.pendingPersistenceSeq[key], "there was nowhere to save it")
        (store.skippedPersistedBookCount, store.skippedPersistedOutboxCount) = (2, 3)

        try await store.resetCorruptedPersistentStore()

        let writer = try XCTUnwrap(store.writer)
        let actor = await writer.persistenceActor()
        await actor.injectFaults(.save, count: .max)
        let sequence = try XCTUnwrap(store.pendingPersistenceSeq[key])
        XCTAssertGreaterThan(sequence, 0)
        XCTAssertLessThan(writer.committedSequence, sequence, "not saved yet")
        XCTAssertEqual(store.skippedPersistedBookCount, 0)
        XCTAssertEqual(store.skippedPersistedOutboxCount, 0)

        let blocked = await store.flushPendingRemoteMutations()
        XCTAssertEqual(blocked, RemoteOutboxFlushResult(attempted: 1, failed: 1))
        XCTAssertTrue(server.calls.isEmpty, "sent before it was saved")
        XCTAssertNotNil(store.pendingRemoteMutations[key])

        await actor.injectFaults(.save, count: 0)
        let result = await store.flushPendingRemoteMutations()
        XCTAssertEqual(result, RemoteOutboxFlushResult(attempted: 1, succeeded: 1))
        XCTAssertEqual(server.writes.map(\.endpoint), ["FavoriteItems"])
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.map(\.id), ["jf-1"])
        XCTAssertEqual(stored.books.first?.isFavorite, true)
        XCTAssertTrue(stored.pendingMutations.isEmpty)
    }
}
