import os
@testable import ShioriCore
import XCTest

/// P2-1: bounded queues and what is recorded about a finished file.
@MainActor
final class DownloadQueueTests: XCTestCase {
    /// Counts how many validations run at once and holds each until released.
    private final class ProcessingGate: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (running: 0, peak: 0, started: 0))
        private let permits = DispatchSemaphore(value: 0)

        var started: Int {
            state.withLock { $0.started }
        }

        var peak: Int {
            state.withLock { $0.peak }
        }

        func validate(_ url: URL) throws -> ValidatedBookMetadata {
            state.withLock { state in
                state.running += 1
                state.started += 1
                state.peak = max(state.peak, state.running)
            }
            _ = permits.wait(timeout: .now() + 60)
            defer { state.withLock { $0.running -= 1 } }
            return try DownloadValidator.validateBookFile(at: url)
        }

        func releaseOne() {
            permits.signal()
        }
    }

    private var harness: DownloadHarness!

    override func setUp() async throws {
        harness = try DownloadHarness()
    }

    override func tearDown() async throws {
        HeldDownloadProtocol.releaseAll()
        harness.manager.cancelAllDownloads()
        harness.tearDown()
    }

    /// A manager whose requests stay unanswered until released.
    private func makeHeldManager() -> DownloadManager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldDownloadProtocol.self]
        return DownloadManager(booksDirectory: harness.booksDirectory, sessionConfiguration: configuration)
    }

    private func item(_ index: Int) -> MangaItem {
        MangaItem(
            id: "book-\(index)", title: "Book \(index)", source: .jellyfin, jellyfinItemId: "item-\(index)",
            jellyfinServerId: "server", jellyfinUserId: "user",
        )
    }

    func testAtMostThreeTransfersRunAndTheRestStartInOrder() async throws {
        let manager = makeHeldManager()
        HeldDownloadProtocol.body = try DownloadFixtures.cbz(.red)
        var finished: [String] = []
        for index in 0 ..< 6 {
            manager.startDownload(item: item(index), jellyfinClient: harness.client) { _ in finished.append("book-\(index)") }
            // Asking again changes nothing.
            manager.startDownload(item: item(index), jellyfinClient: harness.client) { _ in XCTFail("queued twice") }
        }
        XCTAssertEqual(Set(manager.activeTasks.keys), ["book-0", "book-1", "book-2"])
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), ["book-3", "book-4", "book-5"])
        XCTAssertEqual(manager.activeDownloadCount, 6)
        XCTAssertTrue((0 ..< 6).allSatisfy { manager.isTransferInFlight(bookId: "book-\($0)") })
        XCTAssertEqual(manager.progress(for: item(5)).state, .downloading(progress: 0))

        manager.cancelDownload(bookId: "book-4")
        XCTAssertFalse(manager.isTransferInFlight(bookId: "book-4"))
        XCTAssertEqual(manager.progress(for: item(4)).state, .notDownloaded)
        manager.cancelDownload(bookId: "book-0")
        XCTAssertEqual(Set(manager.activeTasks.keys), ["book-1", "book-2", "book-3"], "a free slot is used at once")

        HeldDownloadProtocol.releaseAll()
        try await waitUntil {
            XCTAssertLessThanOrEqual(manager.activeTasks.count, 3)
            return finished.count == 4
        }
        XCTAssertEqual(Set(finished), ["book-1", "book-2", "book-3", "book-5"])
        XCTAssertEqual(manager.activeDownloadCount, 0)
    }

    func testFinishedTransfersAreProcessedOneAtATime() async throws {
        let gate = ProcessingGate()
        let manager = harness.manager
        manager.validateBook = { try gate.validate($0) }
        var order: [String] = []
        manager.onBackgroundDownloadCommitted = { order.append($0.bookId) }
        var staged: [StagedDownload] = []
        try FileManager.default.createDirectory(at: StagedDownload.directory, withIntermediateDirectories: true)
        for index in 0 ..< 3 {
            let attempt = PersistedDownloadAttempt(bookId: "book-\(index)", scope: nil, quality: .original)
            manager.ledger.begin(attempt)
            let url = StagedDownload.temporaryURL()
            let body = try DownloadFixtures.cbz(.red)
            try body.write(to: url)
            staged.append(StagedDownload(url: url, size: Int64(body.count)))
            manager.delegateEvents.yield(.finished(
                DownloadTaskReference(taskId: index, taskDescription: BackgroundTaskMetadata(attempt).taskDescription),
                .success(staged[index]),
            ))
        }
        try await waitUntil { gate.started == 1 && manager.processingQueue.count == 2 }
        XCTAssertEqual(manager.activeCompressionTasks.count, 1)
        XCTAssertEqual(manager.activeDownloadCount, 3)
        XCTAssertTrue(manager.isTransferInFlight(bookId: "book-2"), "waiting for its turn")

        manager.cancelDownload(bookId: "book-1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged[1].url.path), "nobody else would remove it")
        gate.releaseOne()
        gate.releaseOne()
        try await waitUntil { order.count == 2 }
        XCTAssertEqual(order, ["book-0", "book-2"])
        XCTAssertEqual(gate.peak, 1)
        XCTAssertEqual(manager.activeDownloadCount, 0)
    }

    func testQueuedBookIsNotHiddenByASync() async {
        let manager = makeHeldManager()
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: manager, inMemoryStore: true)
        store.books = (0 ..< 5).map(item)
        for index in 0 ..< 4 {
            store.downloadBook(item(index))
        }
        XCTAssertEqual(manager.pendingQueue.map(\.attempt.bookId), ["book-3"])
        let scope = JellyfinLibraryScope(serverId: "server", userId: "user", serverURL: "http://jellyfin.test")
        guard case let .completed(summary) = await store.applyJellyfinSnapshot([], scope: scope) else {
            return XCTFail("sync failed")
        }
        XCTAssertEqual([summary.keptLocal, summary.hidden], [4, 1])
        XCTAssertNotNil(store.book(id: "book-3"))
        XCTAssertNil(store.book(id: "book-4"))
        manager.cancelAllDownloads()
    }

    // MARK: Quality

    /// Accepts a download but not its re-compressed copy.
    private nonisolated static func rejectCompressed(_ url: URL) throws -> ValidatedBookMetadata {
        guard !url.lastPathComponent.contains("-opt") else { throw DownloadValidationError.emptyBook }
        return try DownloadValidator.validateBookFile(at: url)
    }

    private func process(
        _ body: Data,
        quality: DownloadQuality,
        validate: @escaping @Sendable (URL) throws -> ValidatedBookMetadata = { try DownloadValidator.validateBookFile(at: $0) },
    ) throws -> ProcessedDownload {
        let url = try harness.writeTemporaryFile(body)
        let job = DownloadProcessingJob(
            staged: StagedDownload(url: url, size: Int64(body.count)),
            quality: quality,
            displayProfile: nil,
            validate: validate,
        )
        defer { try? FileManager.default.removeItem(at: job.compressedURL) }
        try FileManager.default.createDirectory(at: StagedDownload.directory, withIntermediateDirectories: true)
        return try job.run(onProgress: { _ in })
    }

    func testOnlyAReplacedFileIsRecordedAsCompressed() async throws {
        let noisy = try DownloadFixtures.zip([("001.png", DownloadFixtures.grainyPNG())])
        XCTAssertEqual(try process(noisy, quality: .original).appliedQuality, .original)
        let compressed = try process(noisy, quality: .ultraCompact)
        XCTAssertEqual(compressed.appliedQuality, .ultraCompact)
        XCTAssertLessThan(compressed.size, Int64(noisy.count))
        let kept = try process(noisy, quality: .ultraCompact, validate: Self.rejectCompressed)
        XCTAssertEqual(kept.appliedQuality, .original)
        XCTAssertEqual(kept.size, Int64(noisy.count))
        // Nothing to gain: the compressed copy cannot get any smaller.
        let text = try DownloadFixtures.zip([("a.txt", Data("x".utf8)), ("1.gif", DownloadFixtures.png(.red))])
        let unchanged = try process(text, quality: .ultraCompact)
        XCTAssertLessThanOrEqual(unchanged.size, Int64(text.count))
        XCTAssertEqual(unchanged.appliedQuality == .original, unchanged.size == Int64(text.count))

        for expected in [DownloadQuality.ultraCompact, .original] {
            if expected == .original {
                harness.manager.validateBook = { try Self.rejectCompressed($0) }
            }
            let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
            store.books = [harness.item]
            store.settings.downloadQuality = .ultraCompact
            harness.stub(body: noisy)
            let finished = expectation(description: "event")
            store.onDownloadEvent = { event in
                XCTAssertEqual(event, .completed(
                    bookId: self.harness.bookId,
                    localURL: self.harness.booksDirectory.appendingPathComponent("\(self.harness.bookId).epub"),
                ))
                finished.fulfill()
            }
            store.downloadBook(harness.item)
            await fulfillment(of: [finished], timeout: 60)
            XCTAssertEqual(harness.manager.lastCommittedQuality(for: harness.bookId), expected)
            XCTAssertEqual(store.book(id: harness.bookId)?.optimizedQuality, expected == .original ? nil : expected)
            store.deleteDownloadedFile(for: harness.item)
        }
    }

    func testOptimizationThatChangesNothingKeepsTheRecordedQuality() async throws {
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
        for (previous, shrinks) in [(DownloadQuality?.none, false), (.high, false), (.high, true)] {
            _ = try await harness.download(body: DownloadFixtures.cbz(.red)).get()
            try await waitUntil { harness.manager.pendingBackgroundFinalizations == 0 }
            var book = harness.item
            book.optimizedQuality = previous
            store.books = [book]
            store.compressDownloadedBook = { input, output, _, _, _ in
                try FileManager.default.copyItem(at: input, to: output)
                let size = DownloadValidator.byteCount(of: input)
                return .init(
                    originalBytes: size,
                    compressedBytes: shrinks ? size - 1 : size,
                    processedImageCount: 1,
                    reencodedImageCount: 0,
                )
            }
            let summary = await store.optimizeDownloadedBooks(quality: .compact)
            XCTAssertEqual([summary.optimizedCount, summary.unchangedCount], shrinks ? [1, 0] : [0, 1])
            XCTAssertEqual(store.book(id: harness.bookId)?.optimizedQuality, shrinks ? .compact : previous)
        }
    }

    // MARK: Failures and redirects

    func testFailedDownloadIsReportedAndCancellationIsNot() async throws {
        let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
        store.books = [harness.item]
        var events: [BookDownloadEvent] = []
        store.onDownloadEvent = { events.append($0) }
        harness.stub(status: 500, body: Data("boom".utf8))
        store.downloadBook(harness.item)
        try await waitUntil { !events.isEmpty }
        let message = DownloadValidationError.httpStatus(500).localizedDescription
        XCTAssertEqual(events, [.failed(bookId: harness.bookId, message: message)])

        store.downloadBook(harness.item)
        harness.manager.cancelDownload(bookId: harness.bookId)
        store.downloadBook(MangaItem(id: "../escape", title: "", source: .jellyfin, jellyfinItemId: "1"))
        XCTAssertEqual(events.count, 2)
        guard case .failed(bookId: "../escape", _) = events.last else { return XCTFail("\(events)") }
    }

    func testDownloadThatEndedOnAnotherOriginIsRejected() throws {
        func stage(from response: String, for request: String) throws {
            let file = try harness.writeTemporaryFile(Data("body".utf8))
            let (responseURL, requestURL) = try (XCTUnwrap(URL(string: response)), XCTUnwrap(URL(string: request)))
            let answer = HTTPURLResponse(url: responseURL, statusCode: 200, httpVersion: nil, headerFields: nil)
            let staged = try StagedDownload.stage(file, response: answer, requestURL: requestURL)
            try FileManager.default.removeItem(at: staged.url)
        }
        let origin = "https://jf.example.com/Items/1/Download"
        for same in ["https://jf.example.com/moved", "https://JF.example.com:443/Items/1/Download"] {
            XCTAssertNoThrow(try stage(from: same, for: origin), same)
        }
        for other in ["https://evil.example/x", "http://jf.example.com/x", "https://jf.example.com:8443/x"] {
            XCTAssertThrowsError(try stage(from: other, for: origin), other) {
                XCTAssertEqual($0 as? DownloadValidationError, .crossOriginRedirect)
            }
        }
    }

    // MARK: Wipe

    func testWipeRemovesFilesQueuesAndState() async throws {
        _ = try await harness.download(body: DownloadFixtures.cbz(.red)).get()
        let manager = harness.manager
        try Data("leftover".utf8).write(to: harness.booksDirectory.appendingPathComponent(".partial.tmp"))
        let gate = ValidationGate()
        manager.validateBook = { try gate.validate($0) }
        try harness.start(body: DownloadFixtures.cbz(.blue)) { _ in XCTFail("cancelled") }
        try await waitUntil { gate.firstURL != nil }
        gate.release.signal()

        try await manager.wipeAllDownloadsAndState()

        XCTAssertEqual(try harness.directoryContents(), [])
        XCTAssertEqual(manager.downloadedBytes, 0)
        XCTAssertEqual(manager.activeDownloadCount, 0)
        XCTAssertEqual(harness.progress.state, .notDownloaded)
        XCTAssertFalse(manager.hasLocalFile(harness.item))
        let staged = try? FileManager.default.contentsOfDirectory(atPath: StagedDownload.directory.path)
        XCTAssertEqual(staged ?? [], [])
    }
}

/// Answers every request with `body`, but not before `releaseAll()`.
private final class HeldDownloadProtocol: URLProtocol {
    private struct State {
        var body = Data()
        var held: [@Sendable () -> Void]? = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var body: Data {
        get { state.withLock { $0.body } }
        set { state.withLock { ($0.body, $0.held) = (newValue, []) } }
    }

    /// Later requests are answered right away.
    static func releaseAll() {
        let held = state.withLock { state in
            defer { state.held = nil }
            return state.held ?? []
        }
        held.forEach { $0() }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func stopLoading() {}

    override func startLoading() {
        nonisolated(unsafe) let loader = self
        let answer: @Sendable () -> Void = {
            guard let url = loader.request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
            loader.client?.urlProtocol(loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            loader.client?.urlProtocol(loader, didLoad: Self.body)
            loader.client?.urlProtocolDidFinishLoading(loader)
        }
        let isHeld = Self.state.withLock { state in
            state.held?.append(answer)
            return state.held != nil
        }
        if !isHeld {
            answer()
        }
    }
}
