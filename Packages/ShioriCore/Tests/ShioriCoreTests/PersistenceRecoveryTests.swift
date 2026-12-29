import CoreData
@testable import ShioriCore
import SwiftData
import XCTest

/// Reopening, resetting and erasing the database.
@MainActor
final class PersistenceRecoveryTests: LibrarySandboxTestCase {
    private struct MoveFailed: Error {}
    private let garbage = Data(repeating: 0xA5, count: 8192)

    /// A launch whose database is not one, with the usual SQLite companions next to it.
    private func launchCorrupted(_ sandbox: LibrarySandbox) async throws -> LibraryStore {
        for (suffix, data) in [("", garbage), ("-wal", Data("wal".utf8)), ("-shm", Data("shm".utf8))] {
            try data.write(to: URL(fileURLWithPath: sandbox.storeURL.path + suffix))
        }
        let store = await sandbox.launchAndLoad()
        XCTAssertTrue(store.persistenceLoadFailed)
        XCTAssertTrue(store.isLoaded)
        return store
    }

    private func backups(_ sandbox: LibrarySandbox) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: sandbox.backupsDirectory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: sandbox.backupsDirectory, includingPropertiesForKeys: nil)
    }

    // MARK: Classification

    func testOnlyUnreadableStoresMayBeReset() async throws {
        let sandbox = try makeSandbox()
        let store = try await launchCorrupted(sandbox)
        XCTAssertEqual(store.persistenceFailureKind, .unreadableStore)
        XCTAssertFalse(try XCTUnwrap(store.persistenceLoadErrorMessage).isEmpty)
        XCTAssertTrue(store.canOfferStoreReset)

        for code in [134_100, 134_110, 134_504, 134_599] {
            let inner = NSError(domain: NSCocoaErrorDomain, code: code)
            let outer = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: inner])
            XCTAssertEqual(PersistenceFailureKind(inner, storeURL: nil), .migrationError)
            XCTAssertEqual(PersistenceFailureKind(outer, storeURL: nil), .migrationError)
        }
        for error in [NSError(domain: NSCocoaErrorDomain, code: 259), NSError(domain: NSSQLiteErrorDomain, code: 26)] {
            XCTAssertEqual(PersistenceFailureKind(error, storeURL: nil), .unreadableStore)
        }
    }

    func testMigrationErrorNeverAllowsAReset() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [MangaItem(id: "kept", title: "Kept")]))
        // SwiftData does not say why a container failed to open; the intact file does.
        let opaque = SwiftDataError.loadIssueModelContainer
        XCTAssertEqual(PersistenceFailureKind(opaque, storeURL: sandbox.storeURL), .migrationError)
        let store = await sandbox.launchAndLoad()
        store.markPersistenceFailed(NSError(domain: NSCocoaErrorDomain, code: 134_110))

        XCTAssertTrue(store.persistenceLoadFailed)
        XCTAssertFalse(store.canOfferStoreReset)
        do {
            try await store.resetCorruptedPersistentStore()
            XCTFail("intact data was discarded")
        } catch {
            XCTAssertEqual(error as? PersistenceRecoveryError, .resetNotAllowed)
        }
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.map(\.id), ["kept"])
        XCTAssertEqual(try backups(sandbox), [])
    }

    // MARK: Retry

    func testRetryLoadsTheLibraryOnceItIsReadable() async throws {
        let sandbox = try makeSandbox()
        let intact = try makeSandbox()
        try await intact.seed(.init(books: [Self.row("1", user: "alice"), Self.row("2", user: "bob")]))
        let store = try await launchCorrupted(sandbox)
        XCTAssertNil(store.writer)
        let failedAgain = await store.retryLoadPersistedState()
        XCTAssertFalse(failedAgain)
        XCTAssertEqual(store.persistenceFailureKind, .unreadableStore)

        for suffix in ["", "-wal", "-shm"] {
            let (target, source) = (sandbox.storeURL.path + suffix, intact.storeURL.path + suffix)
            try FileManager.default.removeItem(atPath: target)
            if FileManager.default.fileExists(atPath: source) {
                try FileManager.default.copyItem(atPath: source, toPath: target)
            }
        }
        signIn(store, "alice")
        let succeeded = await store.retryLoadPersistedState()

        XCTAssertTrue(succeeded)
        XCTAssertFalse(store.persistenceLoadFailed)
        XCTAssertNil(store.persistenceLoadErrorMessage)
        XCTAssertNil(store.persistenceFailureKind)
        XCTAssertEqual(store.books.map(\.id), ["jf-1"], "split by account like any other launch")
        store.toggleFavorite(bookId: "jf-1")
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.first { $0.id == "jf-1" }?.isFavorite, true, "writable again")
    }

    func testRetryAfterAFailedReadKeepsWhatWasAddedMeanwhile() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [MangaItem(id: "stored", title: "Stored")]))
        let store = sandbox.launch()
        await store.writer?.persistenceActor().injectFaults(.fetch)
        await store.waitUntilLoaded()
        // The launch load may have been faster than the injected fault.
        if !store.persistenceLoadFailed {
            store.books = []
            await store.writer?.persistenceActor().injectFaults(.fetch)
            await store.loadPersistedState()
        }
        XCTAssertTrue(store.persistenceLoadFailed)
        let archive = try writeArchive([EPUBFixtures.image("1.png")], named: "New.cbz")
        let imported = try await store.importLocalEPUB(from: archive)

        let succeeded = await store.retryLoadPersistedState()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(Set(store.books.map(\.id)), ["stored", imported.id])
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(Set(stored.books.map(\.id)), ["stored", imported.id])
    }

    // MARK: Reset

    func testResetMovesAllFilesIntoOneBackupAndStartsOver() async throws {
        let sandbox = try makeSandbox()
        let store = try await launchCorrupted(sandbox)

        try await store.resetCorruptedPersistentStore()

        XCTAssertFalse(store.persistenceLoadFailed)
        XCTAssertFalse(store.canOfferStoreReset)
        let backup = try XCTUnwrap(backups(sandbox).first)
        XCTAssertEqual(try backups(sandbox).count, 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: backup.path).sorted()
        XCTAssertEqual(files, ["library.sqlite", "library.sqlite-shm", "library.sqlite-wal"])
        XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("library.sqlite")), garbage)
        XCTAssertEqual(try backup.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        store.addShelf(name: "Fresh")
        await store.flushPendingWrites()
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.shelves.last?.name, "Fresh")
    }

    func testInterruptedBackupPutsEveryFileBack() async throws {
        for failingFile in ["library.sqlite", "library.sqlite-wal", "library.sqlite-shm"] {
            let sandbox = try makeSandbox()
            let store = try await launchCorrupted(sandbox)
            store.moveStoreFile = { source, destination in
                if source.lastPathComponent == failingFile {
                    throw MoveFailed()
                }
                try FileManager.default.moveItem(at: source, to: destination)
            }
            do {
                try await store.resetCorruptedPersistentStore()
                XCTFail("\(failingFile): the failure was hidden")
            } catch {
                XCTAssertTrue(error is MoveFailed, "\(error)")
            }
            XCTAssertEqual(try Data(contentsOf: sandbox.storeURL), garbage, failingFile)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: sandbox.storeURL.path + "-wal")), Data("wal".utf8))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: sandbox.storeURL.path + "-shm")), Data("shm".utf8))
            XCTAssertEqual(try backups(sandbox), [])
            XCTAssertTrue(store.canOfferStoreReset, "can be tried again")

            store.moveStoreFile = nil
            try await store.resetCorruptedPersistentStore()
            XCTAssertFalse(store.persistenceLoadFailed)
        }
    }

    // MARK: Shutdown

    func testShutdownWaitsForRunningWritesAndRefusesNewOnes() async throws {
        let sandbox = try makeSandbox()
        let writer = try ShioriPersistenceWriter(
            container: ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL),
            coalescingDelay: 60,
        )
        writer.upsertBook(MangaItem(id: "running", title: "Running"))
        writer.drainNow()
        writer.upsertBook(MangaItem(id: "queued", title: "Queued"))

        await writer.quiesceAndShutdown()

        XCTAssertFalse(writer.hasPendingWrites)
        XCTAssertNil(writer.enqueue { $0.deleteBook(id: "running") })
        do {
            try await writer.flush()
            XCTFail("a closed writer pretended to save")
        } catch {
            XCTAssertEqual(error as? PersistenceWriteError, .readOnlyStore)
        }
        let stored = try await sandbox.persisted()
        XCTAssertEqual(stored.books.map(\.id), ["running"])
    }

    func testBothFactoriesOpenTheSamePlace() throws {
        let sandbox = try makeSandbox()
        let container = try ShioriPersistenceSchema.makeContainer(url: sandbox.storeURL)
        XCTAssertEqual(PersistenceStoreSpec(container: container), .customURL(sandbox.storeURL))
        XCTAssertEqual(try PersistenceStoreSpec(container: ShioriPersistenceSchema.makeContainer(inMemory: true)), .inMemory)
        let named = ModelConfiguration(
            "ShioriStore",
            schema: ShioriPersistenceSchema.schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none,
        )
        XCTAssertEqual(PersistenceStoreSpec.appDefault, .defaultStore(url: named.url), "existing libraries must be found")
    }
}
