import Foundation
@testable import ShioriCore
import SwiftData
import XCTest

/// A library on disk that several launches share, with its own defaults, credentials, caches and ledger.
@MainActor
final class LibrarySandbox {
    let directory: URL
    let defaults: UserDefaults
    let credentials = FakeCredentialStore()
    private(set) var coverResets = 0
    private(set) var coverMemoryClears = 0
    private(set) var cacheErasures = 0
    var cacheErasureError: (any Error)?
    private let suiteName: String

    var storeURL: URL {
        directory.appendingPathComponent("library.sqlite")
    }

    var legacyURL: URL {
        directory.appendingPathComponent("legacy.json")
    }

    var booksDirectory: URL {
        directory.appendingPathComponent("books", isDirectory: true)
    }

    var backupsDirectory: URL {
        directory.appendingPathComponent("backups", isDirectory: true)
    }

    var ledgerURL: URL {
        directory.appendingPathComponent("ledger/ledger.json")
    }

    init() throws {
        suiteName = "library-sandbox-\(UUID().uuidString)"
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A cold launch; the library may still be loading when this returns.
    func launch() -> LibraryStore {
        let client = JellyfinClient(
            sessionConfiguration: MockJellyfinServer.sessionConfiguration(),
            defaults: defaults,
            credentialStore: credentials,
        )
        let store = LibraryStore(
            jellyfinClient: client,
            downloadManager: DownloadManager(
                booksDirectory: booksDirectory,
                sessionConfiguration: MockJellyfinServer.sessionConfiguration(),
                ledgerURL: ledgerURL,
            ),
            defaults: defaults,
            legacyStateURL: legacyURL,
            storeSpec: .customURL(storeURL),
        )
        store.corruptedStoreBackupsDirectory = backupsDirectory
        store.sharedCaches = LibrarySharedCaches(
            clearCoverMemory: { [weak self] in self?.coverMemoryClears += 1 },
            resetCovers: { [weak self] in self?.coverResets += 1 },
            eraseAll: { [weak self] in
                if let error = self?.cacheErasureError {
                    throw error
                }
                self?.cacheErasures += 1
            },
        )
        return store
    }

    func launchAndLoad() async -> LibraryStore {
        let store = launch()
        await store.waitUntilLoaded()
        return store
    }

    /// What a separate reader finds on disk.
    func persisted() async throws -> PersistedLibrarySnapshot {
        let container = try ShioriPersistenceSchema.makeContainer(url: storeURL)
        return try await ShioriPersistenceActor.makeInBackground(container: container).loadSnapshot()
    }

    func seed(_ snapshot: PersistedLibrarySnapshot) async throws {
        let writer = try ShioriPersistenceWriter(container: ShioriPersistenceSchema.makeContainer(url: storeURL))
        writer.enqueue { batch in
            snapshot.books.forEach { batch.upsertBook($0) }
            snapshot.bookmarks.forEach { batch.upsertBookmark($0) }
            snapshot.history.forEach { batch.upsertHistory($0) }
            snapshot.pendingMutations.forEach { batch.upsertPendingMutation($0) }
        }
        try await writer.flush()
    }

    func writeBookFile(_ name: String) throws {
        try FileManager.default.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        try Data("file".utf8).write(to: booksDirectory.appendingPathComponent(name))
    }

    func bookFiles() throws -> [String] {
        guard FileManager.default.fileExists(atPath: booksDirectory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: booksDirectory.path).sorted()
    }
}

@MainActor
class LibrarySandboxTestCase: XCTestCase {
    nonisolated static let serverURL = "http://jf.local:8096"

    func makeSandbox() throws -> LibrarySandbox {
        let sandbox = try LibrarySandbox()
        addTeardownBlock { await sandbox.tearDown() }
        return sandbox
    }

    static func scope(_ user: String, serverId: String = "srv-1", url: String = serverURL) -> JellyfinLibraryScope {
        JellyfinLibraryScope(serverId: serverId, userId: user, serverURL: url)
    }

    func signIn(_ store: LibraryStore, _ user: String, serverId: String = "srv-1", url: String = serverURL) {
        XCTAssertNoThrow(try store.jellyfinClient.saveSession(JellyfinServerSession(
            serverURL: url,
            serverName: "Server",
            serverId: serverId,
            userId: user,
            username: user,
            deviceId: "device",
        ), token: "token-\(user)"))
    }

    static func remoteItem(_ id: String) -> JellyfinBaseItem {
        JellyfinBaseItem(id: id, name: "Book \(id)", type: "Book", seriesName: "Series \(id)")
    }

    /// A row as an earlier version stored it: ID without an account; stamped only when `user` is given.
    static func row(
        _ itemId: String,
        user: String? = nil,
        serverId: String? = nil,
        url: String = serverURL,
        file: String? = nil,
    ) -> MangaItem {
        MangaItem(
            id: "jf-\(itemId)",
            title: "Book \(itemId)",
            seriesName: "Series \(itemId)",
            source: .jellyfin,
            jellyfinItemId: itemId,
            serverURL: url,
            localFileName: file,
            totalPages: 100,
            jellyfinServerId: user == nil ? serverId : serverId ?? "srv-1",
            jellyfinUserId: user,
        )
    }

    static func row(id: String, itemId: String, user: String) -> MangaItem {
        MangaItem(
            id: id, title: "Book \(id)", source: .jellyfin, jellyfinItemId: itemId, serverURL: serverURL, totalPages: 100,
            jellyfinServerId: "srv-1", jellyfinUserId: user,
        )
    }

    @discardableResult
    func sync(
        _ store: LibraryStore,
        _ itemIds: [String],
        as scope: JellyfinLibraryScope,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) async -> JellyfinReconciliationSummary {
        let outcome = await store.applyJellyfinSnapshot(itemIds.map(Self.remoteItem), scope: scope)
        guard case let .completed(summary) = outcome else {
            XCTFail("sync failed: \(outcome)", file: file, line: line)
            return .init()
        }
        return summary
    }
}
