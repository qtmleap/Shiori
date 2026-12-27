import os
@testable import ShioriCore
import XCTest

/// Suspends the fake compressor until the test releases it.
private final class CompressionGate: Sendable {
    private let reached = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()
    private let cancellation = OSAllocatedUnfairLock(initialState: false)

    /// `true` when the compression task had been cancelled by the time it was released.
    var sawCancellation: Bool {
        cancellation.withLock { $0 }
    }

    func hold() async {
        reached.continuation.yield()
        let release = released.stream
        // Unstructured, so that a cancelled compressor still waits for the test.
        await Task.detached { for await _ in release {
            break
        } }.value
        let cancelled = Task.isCancelled
        cancellation.withLock { $0 = cancelled }
    }

    /// `false` when the batch ended, or `timeout` passed, without ever compressing.
    func waitUntilReached(timeout: TimeInterval = 60) async -> Bool {
        let continuation = reached.continuation
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { continuation.finish() }
        for await _ in reached.stream {
            return true
        }
        return false
    }

    func release() {
        released.continuation.yield()
    }

    func batchEnded() {
        reached.continuation.finish()
    }
}

/// Holds a finished parse back until the test releases it, so an eviction can overtake it.
private final class ParseGate: Sendable {
    let parsed = XCTestExpectation(description: "the original file was parsed")
    private let released = DispatchSemaphore(value: 0)

    func parse(_ url: URL) throws -> EPUBDocument {
        let document = try EPUBParser.open(url: url)
        parsed.fulfill()
        _ = released.wait(timeout: .now() + 10)
        return document
    }

    func release() {
        released.signal()
    }
}

@MainActor
final class OptimizationRaceTests: XCTestCase {
    private var harness: DownloadHarness!
    private var store: LibraryStore!
    private var gate: CompressionGate!
    private var bookURL: URL!
    private var original = Data()
    private var optimized = Data()

    override func setUp() async throws {
        harness = try DownloadHarness()
        gate = CompressionGate()
        original = try DownloadFixtures.cbz(.red, pages: 4)
        optimized = try DownloadFixtures.cbz(.red, pages: 2)
        XCTAssertLessThan(optimized.count, original.count)

        bookURL = harness.booksDirectory.appendingPathComponent("\(harness.bookId).epub")
        try original.write(to: bookURL)
        harness.manager.registerLocalFile(
            named: bookURL.lastPathComponent,
            bookId: harness.bookId,
            sizeBytes: Int64(original.count),
        )
        var item = harness.item
        item.localFileName = bookURL.lastPathComponent
        item.fileSizeBytes = Int64(original.count)

        store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
        store.books = [item]
        store.saveState()
        await store.flushPendingWrites()
        installGatedCompressor()
    }

    override func tearDown() async throws {
        EPUBParser.evictCachedDocument(for: bookURL)
        harness.tearDown()
    }

    private func installGatedCompressor() {
        let gate: CompressionGate = gate
        let (input, output) = (Int64(original.count), optimized)
        store.compressDownloadedBook = { _, destination, _, _, _ in
            await gate.hold()
            try output.write(to: destination)
            return EPUBCompressor.Result(
                originalBytes: input,
                compressedBytes: Int64(output.count),
                processedImageCount: 2,
                reencodedImageCount: 2,
            )
        }
    }

    /// Runs `interfere` while the book is being compressed. The compressor is released and the batch awaited even when
    /// `interfere` throws, so a failing test neither hangs nor leaks work into the next one.
    private func optimize(
        whileCompressing interfere: () async throws -> Void = {},
    ) async throws -> LibraryStore.BatchOptimizationSummary {
        let store: LibraryStore = store
        let gate: CompressionGate = gate
        let batch = Task {
            let summary = await store.optimizeDownloadedBooks(quality: .high)
            gate.batchEnded()
            return summary
        }
        let interference: Result<Void, Error>
        do {
            defer { gate.release() }
            let isCompressing = await gate.waitUntilReached()
            XCTAssertTrue(isCompressing, "the batch never compressed the book")
            try await interfere()
            interference = .success(())
        } catch {
            interference = .failure(error)
        }
        let summary = await batch.value
        try interference.get()
        return summary
    }

    private func assertCatalogAndDatabase(
        size: Int,
        quality: DownloadQuality?,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) async throws {
        await store.flushPendingWrites()
        let container = try XCTUnwrap(store.dataStore?.container)
        let persisted = ShioriSwiftDataStore(container: container).fetchAllBooks().first
        for book in [store.book(id: harness.bookId), persisted] {
            XCTAssertEqual(book?.fileSizeBytes, Int64(size), file: file, line: line)
            XCTAssertEqual(book?.optimizedQuality, quality, file: file, line: line)
        }
    }

    func testCommittedReplacementUpdatesDiskCatalogDatabaseAndParserCache() async throws {
        let cached = try EPUBParser.openCached(url: bookURL)
        XCTAssertEqual(cached.pageCount, 4)

        let summary = try await optimize()

        XCTAssertEqual(summary.optimizedCount, 1)
        XCTAssertEqual(summary.savedBytes, Int64(original.count - optimized.count))
        XCTAssertEqual(try Data(contentsOf: bookURL), optimized)
        try await assertCatalogAndDatabase(size: optimized.count, quality: .high)
        XCTAssertEqual(try EPUBParser.openCached(url: bookURL).pageCount, 2, "stale parser cache")
    }

    /// A reader opens the original, and its parse only returns after the optimized file took its place.
    func testParseOvertakenByOptimizationDoesNotRepopulateTheParserCache() async throws {
        let (parseGate, url): (ParseGate, URL) = (ParseGate(), bookURL)
        defer { parseGate.release() }
        let reader = Task.detached { try EPUBParser.openCached(url: url, parse: parseGate.parse).pageCount }
        await fulfillment(of: [parseGate.parsed], timeout: 10)

        let summary = try await optimize()
        XCTAssertEqual(summary.optimizedCount, 1)
        parseGate.release()

        let overtakenPageCount = try await reader.value
        XCTAssertEqual(overtakenPageCount, 4, "the reader did not open the original")
        XCTAssertEqual(try EPUBParser.openCached(url: url).pageCount, 2, "stale document was cached")
    }

    func testOnlyEvictionsOfTheSameBookOrOfEverythingBlockCachePublication() throws {
        let other = harness.booksDirectory.appendingPathComponent("other.epub")
        func isCached(evictingWhileParsing evict: () -> Void) throws -> Bool {
            EPUBParser.evictCachedDocument(for: bookURL)
            let document = try EPUBParser.openCached(url: bookURL) { url in
                defer { evict() }
                return try EPUBParser.open(url: url)
            }
            return try EPUBParser.openCached(url: bookURL) === document
        }
        XCTAssertTrue(try isCached {})
        XCTAssertTrue(try isCached { EPUBParser.evictCachedDocument(for: other) })
        XCTAssertFalse(try isCached { EPUBParser.evictCachedDocument(for: self.bookURL) })
        XCTAssertFalse(try isCached { EPUBParser.clearDocumentCache() })
    }

    func testCancelDuringOptimizationLeavesDiskCatalogAndParserCacheUnchanged() async throws {
        let cached = try EPUBParser.openCached(url: bookURL)

        let summary = try await optimize { store.cancelDownloadOptimization() }

        XCTAssertTrue(summary.wasCancelled)
        XCTAssertEqual(summary.optimizedCount, 0)
        XCTAssertTrue(gate.sawCancellation, "cancellation did not reach the compressor")
        XCTAssertEqual(try Data(contentsOf: bookURL), original)
        try await assertCatalogAndDatabase(size: original.count, quality: nil)
        XCTAssertTrue(try EPUBParser.openCached(url: bookURL) === cached)
    }

    func testDeletingTheDownloadDuringOptimizationDoesNotRecreateIt() async throws {
        let summary = try await optimize { store.deleteDownloadedFile(for: store.live(harness.item)) }

        XCTAssertEqual(summary.optimizedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bookURL.path), "deleted download came back")
        XCTAssertNil(store.book(id: harness.bookId)?.localFileName)
        XCTAssertNil(store.book(id: harness.bookId)?.optimizedQuality)
    }

    func testDeletingTheBookDuringOptimizationDoesNotRecreateItsFile() async throws {
        let summary = try await optimize { store.removeBooks([store.live(harness.item)]) }

        XCTAssertEqual(summary.optimizedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bookURL.path), "deleted download came back")
        XCTAssertNil(store.book(id: harness.bookId))
    }

    /// The new download has started (generation advanced) but has not replaced the file yet.
    func testReDownloadStartedDuringOptimizationBlocksTheStaleCommit() async throws {
        let newer = try DownloadFixtures.cbz(.blue, pages: 3)
        let release = holdDownloadValidation()
        defer { release.signal() }
        let finished = expectation(description: "the download finished")

        let summary = try await optimize {
            harness.start(body: newer) { _ in finished.fulfill() }
        }

        XCTAssertEqual(summary.optimizedCount, 0)
        XCTAssertEqual(try Data(contentsOf: bookURL), original, "stale result committed over a pending download")
        try await assertCatalogAndDatabase(size: original.count, quality: nil)
        release.signal()
        await fulfillment(of: [finished], timeout: 10)
        XCTAssertEqual(try Data(contentsOf: bookURL), newer)
    }

    /// A download that was already running (same generation) replaces the file while it is being compressed.
    func testDownloadFinishingDuringOptimizationIsNotOverwritten() async throws {
        let newer = try DownloadFixtures.cbz(.blue, pages: 3)
        let release = holdDownloadValidation()
        defer { release.signal() }
        let finished = expectation(description: "the download finished")
        harness.start(body: newer) { _ in finished.fulfill() }

        let summary = try await optimize {
            release.signal()
            await fulfillment(of: [finished], timeout: 10)
        }

        XCTAssertEqual(summary.optimizedCount, 0)
        XCTAssertEqual(try Data(contentsOf: bookURL), newer, "stale result overwrote the newer download")
        try await waitUntil { harness.manager.pendingBackgroundFinalizations == 0 }
        try await assertCatalogAndDatabase(size: newer.count, quality: nil)
    }

    private func holdDownloadValidation() -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        harness.manager.validateBook = { url in
            _ = release.wait(timeout: .now() + 10)
            return try DownloadValidator.validateBookFile(at: url)
        }
        return release
    }
}
