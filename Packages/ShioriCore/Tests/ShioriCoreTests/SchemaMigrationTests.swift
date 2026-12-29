import CoreData
@testable import ShioriCore
import SQLite3
import SwiftData
import XCTest

/// An earlier shape of the database, declared by its own model classes.
protocol LegacySchemaFixture {
    static var models: [any PersistentModel.Type] { get }
    /// One row per entity.
    static func makeRows(key: String) -> [any PersistentModel]
}

extension LegacySchemaFixture {
    static var date: Date {
        LegacySchemaDate.value
    }
}

enum LegacySchemaDate {
    static let value = Date(timeIntervalSinceReferenceDate: 700_000_000.25)
}

/// Opens databases written by earlier versions with the current schema. The fixtures are real files on disk, and they
/// are inspected before the upgrade so that a passing test proves something.
@MainActor
final class SchemaMigrationTests: XCTestCase {
    private static let sharedTables: Set = [
        "ZCACHEDBOOKENTITY", "ZCACHEDBOOKMARKENTITY", "ZCACHEDREADINGHISTORYENTITY", "ZCACHEDCUSTOMSHELFENTITY",
        "ZCACHEDJELLYFINFOLDERENTITY",
    ]

    private func makeStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("schema-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("library.sqlite")
    }

    /// Writes one fully populated row per entity; the container is released when this returns.
    private func write(_ fixture: any LegacySchemaFixture.Type, to url: URL) throws {
        let schema = Schema(fixture.models)
        let configuration = ModelConfiguration("ShioriStore", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        for row in fixture.makeRows(key: "key") {
            context.insert(row)
        }
        try context.save()
    }

    // MARK: Inspecting the file

    private func query(_ sql: String, at url: URL) throws -> [String] {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        // Core Data may still be checkpointing the container that was just released.
        sqlite3_busy_timeout(database, 30000)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &statement, nil), SQLITE_OK)
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
        }
        return rows
    }

    private func entityTables(at url: URL) throws -> Set<String> {
        try Set(query("SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE '%ENTITY'", at: url))
    }

    private func columns(of table: String, at url: URL) throws -> Set<String> {
        try Set(query("SELECT name FROM pragma_table_info('\(table)')", at: url))
    }

    private func versionHashes(at url: URL) throws -> [String: Data] {
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: url)
        return try XCTUnwrap(metadata[NSStoreModelVersionHashesKey] as? [String: Data])
    }

    // MARK: Upgrades

    func testReleasedFiveEntityStoreMigratesWithoutLoss() async throws {
        let url = try makeStoreURL()
        try write(FiveEntitySchema.self, to: url)
        XCTAssertEqual(try entityTables(at: url), Self.sharedTables)
        XCTAssertFalse(try columns(of: "ZCACHEDBOOKENTITY", at: url).contains("ZJELLYFINSERVERID"))
        XCTAssertFalse(try columns(of: "ZCACHEDBOOKMARKENTITY", at: url).contains("ZCHAPTERPROGRESS"))
        try assertFixtureMatchesCurrentShelfEntity(at: url)

        let snapshot = try await upgradeAndLoad(url)

        XCTAssertEqual(snapshot.books, [Self.book(isStamped: false)])
        XCTAssertTrue(snapshot.pendingMutations.isEmpty)
        try assertSharedRows(snapshot)
        try await assertNewColumnsPersist(at: url)
    }

    func testSixEntityStoreMigratesWithoutLoss() async throws {
        let url = try makeStoreURL()
        try write(SixEntitySchema.self, to: url)
        XCTAssertEqual(try entityTables(at: url), Self.sharedTables.union(["ZPENDINGREMOTEMUTATIONENTITY"]))
        XCTAssertTrue(try columns(of: "ZCACHEDBOOKENTITY", at: url).contains("ZJELLYFINSERVERID"))
        XCTAssertFalse(try columns(of: "ZCACHEDBOOKMARKENTITY", at: url).contains("ZCHAPTERPROGRESS"))
        try assertFixtureMatchesCurrentShelfEntity(at: url)

        let snapshot = try await upgradeAndLoad(url)

        XCTAssertEqual(snapshot.books, [Self.book(isStamped: true)])
        let mutation = try XCTUnwrap(snapshot.pendingMutations.first)
        XCTAssertEqual(snapshot.pendingMutations.count, 1)
        XCTAssertEqual(mutation.key, PendingRemoteMutationKey(
            serverId: "serverId", userId: "userId", bookId: "key", field: .progress,
        ))
        XCTAssertEqual(mutation.generation, 9_000_000_000)
        XCTAssertEqual(mutation.progressAction, .updatePosition)
        XCTAssertEqual(mutation.chapterProgress, 0.5)
        XCTAssertEqual(mutation.lastReadDate, LegacySchemaDate.value)
        try assertSharedRows(snapshot)
        try await assertNewColumnsPersist(at: url)
    }

    /// The nested fixture classes must be the same entities to Core Data as the app's own: an entity that never changed
    /// has the same version hash in both.
    private func assertFixtureMatchesCurrentShelfEntity(at url: URL) throws {
        let currentURL = try makeStoreURL()
        _ = try ShioriPersistenceSchema.makeContainer(url: currentURL)
        let (fixture, current) = try (versionHashes(at: url), versionHashes(at: currentURL))
        for entity in ["CachedCustomShelfEntity", "CachedJellyfinFolderEntity", "CachedReadingHistoryEntity"] {
            XCTAssertNotNil(fixture[entity])
            XCTAssertEqual(fixture[entity], current[entity], entity)
        }
        XCTAssertNotEqual(fixture["CachedBookmarkEntity"], current["CachedBookmarkEntity"], "nothing to migrate")
    }

    private func upgradeAndLoad(_ url: URL) async throws -> PersistedLibrarySnapshot {
        let container = try ShioriPersistenceSchema.makeContainer(url: url)
        return try await ShioriPersistenceActor.makeInBackground(container: container).loadSnapshot()
    }

    private func assertSharedRows(_ snapshot: PersistedLibrarySnapshot) throws {
        XCTAssertEqual(snapshot.bookmarks, [ShioriBookmark(
            id: "key", bookId: "key", bookTitle: "bookTitle", pageIndex: 7, totalPages: 7, chapterTitle: "chapterTitle",
            note: "note", ribbonColor: .indigo, createdAt: LegacySchemaDate.value, updatedAt: LegacySchemaDate.value,
        )])
        XCTAssertNil(snapshot.bookmarks[0].chapterProgress)
        XCTAssertEqual(snapshot.history, [ReadingHistoryEntry(
            id: "key", bookId: "key", bookTitle: "bookTitle", pageIndex: 7, totalPages: 7, readAt: LegacySchemaDate.value,
        )])
        XCTAssertEqual(snapshot.shelves, [CustomShelf(
            id: "key", name: "name", iconName: "iconName", appearanceOverride: .walnut, createdAt: LegacySchemaDate.value,
        )])
    }

    /// Writes to everything the migration added and reads it back after another cold open.
    private func assertNewColumnsPersist(at url: URL) async throws {
        XCTAssertTrue(try columns(of: "ZCACHEDBOOKMARKENTITY", at: url).contains("ZCHAPTERPROGRESS"))
        var bookmark = ShioriBookmark(id: "new", bookId: "key", bookTitle: "T", pageIndex: 1, totalPages: 2)
        bookmark.chapterProgress = 0.625
        var book = Self.book(isStamped: true)
        book.jellyfinUserId = "someone"
        let mutation = PendingRemoteMutation(
            key: PendingRemoteMutationKey(serverId: "s", userId: "u", bookId: "key", field: .favorite),
            jellyfinItemId: "i", generation: 1, updatedAt: LegacySchemaDate.value, favoriteValue: true,
        )
        do {
            let writer = try ShioriPersistenceWriter(container: ShioriPersistenceSchema.makeContainer(url: url))
            writer.enqueue { [bookmark, book] batch in
                batch.upsertBook(book)
                batch.upsertBookmark(bookmark)
                batch.upsertPendingMutation(mutation)
            }
            try await writer.flush()
        }
        let reopened = try await upgradeAndLoad(url)
        XCTAssertEqual(reopened.books, [book])
        XCTAssertEqual(reopened.bookmarks.first { $0.id == "new" }?.chapterProgress, 0.625)
        XCTAssertNil(try XCTUnwrap(reopened.bookmarks.first { $0.id == "key" }).chapterProgress)
        XCTAssertTrue(reopened.pendingMutations.contains(mutation))
        let folder = try ShioriSwiftDataStore(url: url).fetchCachedJellyfinFolder(serverId: "serverId", parentId: "parentId")
        XCTAssertEqual(folder.map(\.id), ["itemId"])
    }

    /// The row written by the fixtures.
    private static func book(isStamped: Bool) -> MangaItem {
        MangaItem(
            id: "key", title: "title", seriesName: "seriesName", volumeNumber: 2.5, author: "author", overview: "overview",
            source: .jellyfin, jellyfinItemId: "jellyfinItemId", jellyfinParentId: "jellyfinParentId",
            primaryImageTag: "primaryImageTag", serverURL: "http://jf.local:8096", localFileName: "localFileName",
            fileExtension: "fileExtension", fileSizeBytes: 9_000_000_000, optimizedQuality: .high, currentPage: 7,
            totalPages: 7, isCompleted: true, isFavorite: true, lastReadDate: LegacySchemaDate.value,
            dateAdded: LegacySchemaDate.value, preferredDirection: .ltr, singleCoverOverride: true, spreadShiftOverride: true,
            preferredSpreadMode: .double, preferredVerticalMode: true, preferredMarginCrop: true,
            shelfIds: ["shelfIds", "b"], tags: ["tags", "b"], genres: ["genres", "b"], publicationYear: 7,
            jellyfinServerId: isStamped ? "jellyfinServerId" : nil, jellyfinUserId: isStamped ? "jellyfinUserId" : nil,
            remoteMissingSince: isStamped ? LegacySchemaDate.value : nil, chapterProgress: isStamped ? 0.5 : 0,
            syncedProgressRatio: isStamped ? 0.5 : nil, syncedPositionTicks: isStamped ? 9_000_000_000 : nil,
            remoteRunTimeTicks: isStamped ? 9_000_000_000 : nil,
        )
    }
}
