import os
@testable import ShioriCore
import XCTest

/// Holds the first caller until released; later callers pass.
final class FirstCallGate: Sendable {
    let reached = XCTestExpectation(description: "the first call is held")
    private let released = AsyncStream<Void>.makeStream()
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var calls: Int {
        count.withLock { $0 }
    }

    func pass() async {
        let isFirst = count.withLock { count in
            count += 1
            return count == 1
        }
        guard isFirst else { return }
        reached.fulfill()
        let release = released.stream
        // Unstructured, so that a cancelled caller still waits for the test.
        await Task.detached { for await _ in release {
            break
        } }.value
    }

    func release() {
        released.continuation.yield()
    }

    /// Reads the directory first, so the held result describes it as it was before the test changes it.
    func scan(_ directory: URL) async -> LocalFileScan {
        let result = await DownloadManager.scanDirectory(directory)
        await pass()
        return result
    }
}

/// UT-P1-9: background results that were overtaken by a newer change are discarded.
@MainActor
final class ConcurrencyGenerationTests: XCTestCase {
    private var harness: DownloadHarness!
    private var manager: DownloadManager {
        harness.manager
    }

    override func setUp() async throws {
        harness = try DownloadHarness()
        await settleScans()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    /// Waits for the pending scan and any repetition of it.
    private func settleScans() async {
        while let task = manager.refreshTask {
            await task.value
            if manager.refreshTask == task {
                return
            }
        }
    }

    /// Runs `change` while a directory scan that `start` requested is held back, then lets the scan finish.
    /// Returns once the held scan has run to its end, even if it was superseded, along with any repetition.
    private func whileScanIsHeld(
        startedBy start: @MainActor (DownloadManager) -> Void = { $0.refreshLocalFileIndex() },
        _ change: () async throws -> Void,
    ) async throws -> FirstCallGate {
        let gate = FirstCallGate()
        manager.scanLocalFiles = { await gate.scan($0) }
        defer { gate.release() }
        start(manager)
        let held = try XCTUnwrap(manager.refreshTask)
        await fulfillment(of: [gate.reached], timeout: 10)
        try await change()
        gate.release()
        await held.value
        await settleScans()
        return gate
    }

    // MARK: Directory scan

    func testLateScanDoesNotHideAnImportedBook() async throws {
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: manager, inMemoryStore: true)
        let body = try DownloadFixtures.cbz(.red)
        let source = try harness.writeTemporaryFile(body)
        var imported: MangaItem?

        let gate = try await whileScanIsHeld { imported = try await store.importLocalEPUB(from: source) }

        let item = try XCTUnwrap(imported)
        XCTAssertTrue(manager.hasLocalFile(item), "the stale scan hid the import")
        XCTAssertNotNil(manager.localURL(for: item))
        XCTAssertTrue(manager.isDownloaded(item))
        XCTAssertEqual(manager.downloadedBytes, Int64(body.count))
        XCTAssertEqual(gate.calls, 2, "expected exactly one fresh scan")
    }

    func testLateScanDoesNotHideAFinishedDownload() async throws {
        let body = try DownloadFixtures.cbz(.red)

        let gate = try await whileScanIsHeld { _ = try await harness.download(body: body).get() }

        XCTAssertTrue(manager.hasLocalFile(harness.item), "the stale scan hid the download")
        XCTAssertEqual(harness.progress.state, .downloaded)
        XCTAssertEqual(manager.downloadedBytes, Int64(body.count))
        XCTAssertEqual(gate.calls, 2, "expected exactly one fresh scan")
    }

    func testLateScanDoesNotResurrectADeletedFile() async throws {
        _ = try await harness.download(body: DownloadFixtures.cbz(.red)).get()

        let gate = try await whileScanIsHeld { manager.deleteDownloadedFile(for: harness.item) }

        XCTAssertFalse(manager.hasLocalFile(harness.item), "the stale scan brought the file back")
        XCTAssertNil(manager.localURL(for: harness.item))
        XCTAssertEqual(harness.progress.state, .notDownloaded)
        XCTAssertEqual(manager.downloadedBytes, 0)
        XCTAssertEqual(gate.calls, 2, "expected exactly one fresh scan")
    }

    /// The names match again afterwards, only the size of the stale scan is wrong.
    func testLateScanDoesNotRestoreTheSizeOfAReplacedDownload() async throws {
        _ = try await harness.download(body: DownloadFixtures.cbz(.red, pages: 1)).get()
        let newer = try DownloadFixtures.cbz(.blue, pages: 6)
        let revision = manager.localFilesRevision

        _ = try await whileScanIsHeld { _ = try await harness.download(body: newer).get() }

        XCTAssertEqual(manager.downloadedBytes, Int64(newer.count))
        XCTAssertEqual(manager.localFilesRevision, revision, "the file names did not change")
    }

    func testSupersededScanIsDroppedWithoutARepetition() async throws {
        let gate = try await whileScanIsHeld {
            manager.refreshLocalFileIndex()
            await settleScans()
            manager.registerLocalFile(named: "\(harness.bookId).epub", bookId: harness.bookId, sizeBytes: 5)
        }
        XCTAssertEqual(gate.calls, 2)
        XCTAssertTrue(manager.hasLocalFile(harness.item))
    }

    func testFileRegisteredWithoutASizeIsCountedOnce() async throws {
        let name = "\(harness.bookId).epub"
        try Data(count: 10).write(to: harness.booksDirectory.appendingPathComponent(name))

        let gate = try await whileScanIsHeld(startedBy: { $0.registerLocalFile(named: name) }, {
            XCTAssertTrue(manager.hasLocalFile(harness.item))
            XCTAssertEqual(manager.downloadedBytes, 0, "only the scan may count the file")
            manager.refreshLocalFileIndex()
            await settleScans()
            XCTAssertEqual(manager.downloadedBytes, 10)
        })

        XCTAssertEqual(manager.downloadedBytes, 10, "the file was counted twice")
        XCTAssertEqual(gate.calls, 2)
    }

    func testDeletionBeforeTheSizeIsKnownLeavesNoBytesBehind() async throws {
        let name = "\(harness.bookId).epub"
        try Data(count: 10).write(to: harness.booksDirectory.appendingPathComponent(name))

        let gate = try await whileScanIsHeld(startedBy: { $0.registerLocalFile(named: name) }, {
            manager.deleteDownloadedFile(for: harness.item)
        })

        XCTAssertFalse(manager.hasLocalFile(harness.item))
        XCTAssertEqual(manager.downloadedBytes, 0)
        XCTAssertEqual(gate.calls, 2, "expected exactly one fresh scan")
    }

    func testRescanPublishesARevisionOnlyWhenFileNamesChange() async throws {
        let revision = manager.localFilesRevision
        manager.refreshLocalFileIndex()
        await settleScans()
        XCTAssertEqual(manager.localFilesRevision, revision, "nothing changed")

        let file = harness.booksDirectory.appendingPathComponent("\(harness.bookId).epub")
        try Data(count: 10).write(to: file)
        manager.refreshLocalFileIndex()
        await settleScans()
        XCTAssertEqual(manager.localFilesRevision, revision + 1)
        XCTAssertTrue(manager.hasLocalFile(harness.item))

        try Data(count: 25).write(to: file)
        manager.refreshLocalFileIndex()
        await settleScans()
        XCTAssertEqual(manager.localFilesRevision, revision + 1, "only the size changed")
        XCTAssertEqual(manager.downloadedBytes, 25)
    }

    // MARK: Catalog snapshot

    func testLateCatalogGenerationDoesNotOverwriteANewerOne() async throws {
        let first = MangaItem(id: "1", title: "Alpha 1", seriesName: "Alpha", volumeNumber: 1)
        let second = MangaItem(id: "2", title: "Beta 1", seriesName: "Beta", volumeNumber: 1)
        let changes: [(names: Set<String>, apply: (CatalogStore) -> Void)] = [
            (["Alpha", "Beta"], { $0.insert([(second, nil)], atFront: false) }),
            ([], { $0.remove(ids: ["1"]) }),
            (["Beta"], { $0.replaceAll([second], rebuildSynchronously: true) }),
        ]
        for (names, change) in changes {
            let catalog = CatalogStore()
            catalog.revalidateDebounce = 0
            let gate = FirstCallGate()
            catalog.didComputeSnapshot = { _ in await gate.pass() }
            defer { gate.release() }

            catalog.insert([(first, nil)], atFront: false)
            let staleGeneration = catalog.catalogGeneration
            let stalePass = try XCTUnwrap(catalog.revalidateTask)
            await fulfillment(of: [gate.reached], timeout: 10)
            change(catalog)
            await catalog.waitForDerivedCaches()
            XCTAssertEqual(Set(catalog.allSeriesGroups.map(\.name)), names)

            gate.release()
            await stalePass.value

            XCTAssertEqual(Set(catalog.allSeriesGroups.map(\.name)), names, "stale snapshot applied")
            XCTAssertGreaterThan(catalog.catalogGeneration, staleGeneration)
            XCTAssertEqual(catalog.snapshot.generation, catalog.catalogGeneration)
            XCTAssertFalse(catalog.isRevalidating)
        }
    }
}
