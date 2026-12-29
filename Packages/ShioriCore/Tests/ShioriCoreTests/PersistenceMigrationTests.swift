@testable import ShioriCore
import SwiftData
import XCTest

/// Mirrors the legacy `shiori_library_state.json` layout.
private struct LegacyLibraryFile: Encodable {
    var books: [MangaItem]
    var bookmarks: [ShioriBookmark] = []
    var history: [ReadingHistoryEntry] = []
    var shelves: [CustomShelf] = CustomShelf.defaultShelves
    var settings = ReaderSettings()
    var didSeedSamples = true
}

/// Temporary files and an isolated defaults suite; nothing touches `Documents` or `UserDefaults.standard`.
private struct Sandbox {
    let directory: URL
    let defaults: UserDefaults

    var storeURL: URL {
        directory.appendingPathComponent("library.sqlite")
    }

    var legacyURL: URL {
        directory.appendingPathComponent("shiori_library_state.json")
    }

    var booksDirectory: URL {
        directory.appendingPathComponent("books", isDirectory: true)
    }
}

@MainActor
final class PersistenceMigrationTests: XCTestCase {
    private func makeSandbox() throws -> Sandbox {
        let name = "shiori-migration-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        return Sandbox(directory: directory, defaults: defaults)
    }

    /// An app launch: a new container on the same SQLite file.
    private func launch(_ sandbox: Sandbox, container: ModelContainer? = nil) async throws -> LibraryStore {
        let store = try LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: sandbox.booksDirectory),
            container: container ?? ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL),
            defaults: sandbox.defaults,
            legacyStateURL: sandbox.legacyURL,
        )
        await store.waitUntilLoaded()
        return store
    }

    private func write(_ legacy: LegacyLibraryFile, to sandbox: Sandbox) throws {
        try JSONEncoder().encode(legacy).write(to: sandbox.legacyURL)
    }

    private func emptyLibrary(_ store: LibraryStore) async {
        store.removeBooks(store.books)
        await store.flushPendingWrites()
    }

    // MARK: - Legacy JSON migration

    func testLegacyLibraryMigratesOnceAndStaysDeletedAfterRestart() async throws {
        let sandbox = try makeSandbox()
        var legacy = LegacyLibraryFile(books: [MangaItem(id: "legacy-1", title: "Legacy")])
        legacy.settings.loupeMagnification = 3.5
        try write(legacy, to: sandbox)

        let first = try await launch(sandbox)
        XCTAssertEqual(first.books.map(\.id), ["legacy-1"])
        XCTAssertEqual(first.settings.loupeMagnification, 3.5)
        first.settings.loupeMagnification = 1.5
        first.saveSettings()
        await emptyLibrary(first)

        let second = try await launch(sandbox)
        XCTAssertTrue(second.books.isEmpty, "the legacy JSON was imported again")
        XCTAssertEqual(second.settings.loupeMagnification, 1.5, "legacy settings overwrote newer ones")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.legacyURL.path))
    }

    func testOneDamagedLegacyRecordCostsOnlyItself() async throws {
        let sandbox = try makeSandbox()
        let books = [MangaItem(id: "first", title: "First"), MangaItem(id: "last", title: "Last")]
        try write(LegacyLibraryFile(
            books: books,
            bookmarks: [ShioriBookmark(id: "mark", bookId: "first", bookTitle: "First", pageIndex: 1, totalPages: 9)],
            history: [ReadingHistoryEntry(id: "entry", bookId: "last", bookTitle: "Last", pageIndex: 2, totalPages: 9)],
            shelves: [CustomShelf(id: "mine", name: "Mine")],
        ), to: sandbox)
        try editLegacyFile(of: sandbox) { json in
            for key in ["books", "bookmarks", "history", "shelves"] {
                let records = try XCTUnwrap(json[key] as? [Any])
                json[key] = [["id": 42]] + records + [NSNull(), "text"]
            }
        }

        let first = try await launch(sandbox)
        XCTAssertEqual(first.books.map(\.id), ["first", "last"])
        XCTAssertEqual(first.bookmarks.map(\.id), ["mark"])
        XCTAssertEqual(first.history.map(\.id), ["entry"])
        XCTAssertEqual(first.shelves.map(\.id), ["mine"])
        XCTAssertEqual(first.skippedLegacyRecordCount, 12)

        let second = try await launch(sandbox)
        XCTAssertEqual(Set(second.books.map(\.id)), ["first", "last"], "saved")
        XCTAssertEqual(second.skippedLegacyRecordCount, 0, "not migrated again")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.legacyURL.path), "kept for a later repair")
    }

    func testLegacyLibraryWithoutAnyReadableBookIsNotMarkedAsMigrated() async throws {
        let sandbox = try makeSandbox()
        try write(LegacyLibraryFile(books: [MangaItem(id: "legacy-1", title: "Legacy")]), to: sandbox)
        let intact = try Data(contentsOf: sandbox.legacyURL)
        try editLegacyFile(of: sandbox) { $0["books"] = [["unknown": 1]] }
        let first = try await launch(sandbox)
        XCTAssertTrue(first.books.isEmpty)

        try intact.write(to: sandbox.legacyURL)
        let second = try await launch(sandbox)
        XCTAssertEqual(second.books.map(\.id), ["legacy-1"])
    }

    func testUnreadableLegacySettingsDoNotBlockTheBooksOrReplaceCurrentSettings() async throws {
        let sandbox = try makeSandbox()
        let settings = SettingsStore(defaults: sandbox.defaults)
        settings.settings.loupeMagnification = 3.5
        settings.save()
        try write(LegacyLibraryFile(books: [MangaItem(id: "legacy-1", title: "Legacy")]), to: sandbox)
        try editLegacyFile(of: sandbox) { json in
            json["settings"] = "damaged"
            json["history"] = nil
        }
        let store = try await launch(sandbox)
        XCTAssertEqual(store.books.map(\.id), ["legacy-1"])
        XCTAssertEqual(store.settings.loupeMagnification, 3.5)
    }

    private func editLegacyFile(of sandbox: Sandbox, _ edit: (inout [String: Any]) throws -> Void) throws {
        let data = try Data(contentsOf: sandbox.legacyURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        try edit(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: sandbox.legacyURL)
    }

    /// Installs that migrated before the marker existed already have rows in the store.
    func testStoreWithBooksButNoMarkerNeverImportsLegacyLibrary() async throws {
        let sandbox = try makeSandbox()
        try ShioriSwiftDataStore(url: sandbox.storeURL).upsertBook(MangaItem(id: "stored-1", title: "Stored"))
        try write(LegacyLibraryFile(books: [MangaItem(id: "legacy-1", title: "Legacy")]), to: sandbox)

        let first = try await launch(sandbox)
        XCTAssertEqual(first.books.map(\.id), ["stored-1"])
        await emptyLibrary(first)

        let second = try await launch(sandbox)
        XCTAssertTrue(second.books.isEmpty, "the legacy JSON was imported after emptying the library")
    }

    func testMigrationThatCouldNotBeSavedRunsAgainOnNextLaunch() async throws {
        let sandbox = try makeSandbox()
        try write(LegacyLibraryFile(books: [MangaItem(id: "legacy-1", title: "Legacy")]), to: sandbox)
        _ = try ShioriSwiftDataStore(url: sandbox.storeURL) // creates the empty store
        let readOnly = ModelConfiguration(
            "ShioriStore",
            schema: ShioriPersistenceSchema.schema,
            url: sandbox.storeURL,
            allowsSave: false,
            cloudKitDatabase: .none,
        )

        let first = try await launch(
            sandbox,
            container: ModelContainer(for: ShioriPersistenceSchema.schema, configurations: [readOnly]),
        )
        XCTAssertEqual(first.books.map(\.id), ["legacy-1"])
        XCTAssertNotNil(first.writer?.lastWriteError, "precondition: the migration was not saved")

        let second = try await launch(sandbox)
        XCTAssertEqual(second.books.map(\.id), ["legacy-1"], "the library was lost")
    }

    // MARK: - Empty library

    func testCustomShelvesSurviveRestartsOfAnEmptyLibrary() async throws {
        let sandbox = try makeSandbox()
        let first = try await launch(sandbox)
        first.addShelf(name: "Signed copies")
        await first.flushPendingWrites()
        let firstId = try XCTUnwrap(first.shelves.last?.id)

        let second = try await launch(sandbox)
        XCTAssertTrue(second.books.isEmpty)
        XCTAssertTrue(second.shelves.contains { $0.id == firstId }, "shelf not loaded without books")
        second.addShelf(name: "Lent out")
        await second.flushPendingWrites()
        let secondId = try XCTUnwrap(second.shelves.last?.id)

        let third = try await launch(sandbox)
        let ids = third.shelves.map(\.id)
        XCTAssertEqual(ids, CustomShelf.defaultShelves.map(\.id) + [firstId, secondId])
    }

    // MARK: - Cold reopen (UT-P0-4)

    func testEveryPersistedFieldSurvivesAColdDiskReopen() async throws {
        let sandbox = try makeSandbox()
        let written = Self.fullSnapshot
        try await Self.write(written, to: sandbox.storeURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sandbox.storeURL.path))

        let container = try ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL)
        let actor = await ShioriPersistenceActor.makeInBackground(container: container)
        let read = try await actor.loadSnapshot()

        XCTAssertEqual(read.books, written.books)
        XCTAssertEqual(read.bookmarks, written.bookmarks)
        XCTAssertEqual(read.history, written.history)
        XCTAssertEqual(read.shelves, written.shelves)
        XCTAssertEqual(read.pendingMutations, written.pendingMutations)
    }

    func testGarbageStoreFileFailsToOpenAndIsLeftUntouched() throws {
        let sandbox = try makeSandbox()
        // Non-empty: SQLite treats a zero-length file as a valid empty database.
        let garbage = Data(repeating: 0xA5, count: 8192)
        try garbage.write(to: sandbox.storeURL)

        XCTAssertThrowsError(try ShioriSwiftDataStore(url: sandbox.storeURL))
        XCTAssertEqual(try Data(contentsOf: sandbox.storeURL), garbage)
    }

    /// Goes through the app's writer, then releases it so the next open is cold.
    private static func write(_ snapshot: PersistedLibrarySnapshot, to url: URL) async throws {
        let writer = try ShioriPersistenceWriter(container: ShioriPersistenceSchema.makeContainer(url: url))
        writer.enqueue { batch in
            snapshot.books.forEach { batch.upsertBook($0) }
            snapshot.bookmarks.forEach { batch.upsertBookmark($0) }
            batch.replaceHistory(snapshot.history)
            batch.replaceShelves(snapshot.shelves)
            snapshot.pendingMutations.forEach { batch.upsertPendingMutation($0) }
        }
        try await writer.flush()
    }

    /// Every optional set and every default overridden, with fixed dates.
    private static var fullSnapshot: PersistedLibrarySnapshot {
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000.25)
        let book = MangaItem(
            id: "jf-full", title: "Title", seriesName: "Series", volumeNumber: 2.5, author: "Author",
            overview: "Overview", source: .jellyfin, jellyfinItemId: "item", jellyfinParentId: "parent",
            primaryImageTag: "tag", serverURL: "http://jf.local:8096", localFileName: "jf-full.cbz",
            fileExtension: "cbz", fileSizeBytes: 5_000_000_000, optimizedQuality: .high, currentPage: 7,
            totalPages: 90, isCompleted: true, isFavorite: true, lastReadDate: date,
            dateAdded: date.addingTimeInterval(-60), preferredDirection: .ltr, singleCoverOverride: false,
            spreadShiftOverride: true, preferredSpreadMode: .double, preferredVerticalMode: true,
            preferredMarginCrop: true, shelfIds: ["shelf-b", "shelf-a"], tags: ["one", "two"], genres: ["genre"],
            publicationYear: 2024, jellyfinServerId: "srv-1", jellyfinUserId: "user-1",
            remoteMissingSince: date.addingTimeInterval(-30), chapterProgress: 0.375,
            syncedProgressRatio: 0.625, syncedPositionTicks: 123_456_789_012, remoteRunTimeTicks: 987_654_321_098,
        )
        let bookmark = ShioriBookmark(
            id: "mark", bookId: book.id, bookTitle: "Title", pageIndex: 3, totalPages: 90,
            chapterTitle: "Chapter", note: "Note", ribbonColor: .allCases.last ?? .crimson,
            createdAt: date.addingTimeInterval(-20), updatedAt: date,
        )
        let history = ReadingHistoryEntry(
            id: "history", bookId: book.id, bookTitle: "Title", pageIndex: 7, totalPages: 90, readAt: date,
        )
        let shelves = [
            CustomShelf(id: "shelf-b", name: "B", iconName: "star", appearanceOverride: .walnut, createdAt: date),
            CustomShelf(id: "shelf-a", name: "A", createdAt: date.addingTimeInterval(-10)),
        ]
        func key(_ field: RemoteMutationField) -> PendingRemoteMutationKey {
            PendingRemoteMutationKey(serverId: "srv-1", userId: "user-1", bookId: book.id, field: field)
        }
        let favorite = PendingRemoteMutation(
            key: key(.favorite), jellyfinItemId: "item", generation: 4,
            updatedAt: date.addingTimeInterval(-5), favoriteValue: true,
        )
        let progress = PendingRemoteMutation(
            key: key(.progress), jellyfinItemId: "item", generation: 9_000_000_000, updatedAt: date,
            progressAction: .markCompleted, currentPage: 7, totalPages: 90, chapterProgress: 0.375,
            isCompleted: true, lastReadDate: date, fileExtension: "cbz", runTimeTicks: 987_654_321_098,
        )
        return PersistedLibrarySnapshot(
            books: [book],
            bookmarks: [bookmark],
            history: [history],
            shelves: shelves,
            pendingMutations: [favorite, progress],
        )
    }
}
