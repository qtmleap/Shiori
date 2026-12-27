@testable import ShioriCore
import UIKit
import XCTest

final class JellyfinDateCodingTests: XCTestCase {
    /// What `JellyfinDateCoding` used before `Date.ISO8601FormatStyle`.
    private func formatter(fractional: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter
    }

    func testParsingMatchesTheFormerFormatter() {
        let (fractional, whole) = (formatter(fractional: true), formatter(fractional: false))
        let raws = [
            "2024-05-06T07:08:09Z", "2024-05-06T07:08:09.1Z", "2024-05-06T07:08:09.123Z", "2024-05-06T07:08:09.1234567Z",
            "2024-05-06T07:08:09.0000000Z", "2024-05-06T07:08:09.9999999Z", "2024-05-06T07:08:09+09:00",
            "2024-05-06T07:08:09.1234567-05:30", "2063-11-10T01:15:56.9609993Z", "0001-01-01T00:00:00.0000000Z",
            "2024-05-06T07:08:09", "2024-05-06", "2024-13-06T07:08:09Z", "garbage",
        ]
        for raw in raws {
            let expected = fractional.date(from: raw) ?? whole.date(from: raw)
            let parsed = JellyfinDateCoding.parse(raw)
            XCTAssertEqual(parsed == nil, expected == nil, raw)
            if let parsed, let expected {
                XCTAssertEqual(parsed.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.000001, raw)
            }
        }
        XCTAssertNil(JellyfinDateCoding.parse(nil))
        XCTAssertNil(JellyfinDateCoding.parse(""))
    }

    func testFormattingMatchesTheFormerFormatterAndRoundTrips() {
        let reference = formatter(fractional: true)
        for step in 0 ..< 2000 {
            // Covers every millisecond value plus sub-millisecond rests.
            let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(step) * 1.0013)
            let raw = JellyfinDateCoding.format(date)
            XCTAssertEqual(raw, reference.string(from: date))
            XCTAssertEqual(JellyfinDateCoding.parse(raw), reference.date(from: raw), raw)
            // The same date as .NET writes it, with rests from 0000 to 9999.
            let long = raw.dropLast() + String(format: "%04dZ", (step * 5003) % 10000)
            XCTAssertEqual(JellyfinDateCoding.parse(String(long)), reference.date(from: String(long)), String(long))
        }
    }
}

final class SeededShuffleTests: XCTestCase {
    func testShuffleIsADeterministicPermutation() {
        let items = Array(0 ..< 50)
        for seed in [0, 1, UInt64.max] {
            let shuffled = CatalogComputation.seededShuffle(items, seed: seed)
            XCTAssertEqual(shuffled, CatalogComputation.seededShuffle(items, seed: seed))
            XCTAssertNotEqual(shuffled, items)
            XCTAssertEqual(shuffled.sorted(), items)
        }
        XCTAssertNotEqual(
            CatalogComputation.seededShuffle(items, seed: 1),
            CatalogComputation.seededShuffle(items, seed: 2),
        )
        XCTAssertEqual(CatalogComputation.seededShuffle([Int](), seed: 1), [])
        XCTAssertEqual(CatalogComputation.seededShuffle([7], seed: 1), [7])
    }

    func testRandomSeriesIsAPrefixOfTheShuffle() {
        let groups = (0 ..< 20).map { MangaSeriesGroup(id: "\($0)", name: "\($0)", books: []) }
        let expected = CatalogComputation.seededShuffle(groups.map(\.id), seed: 9).prefix(5)
        XCTAssertEqual(CatalogComputation.randomSeries(from: groups, seed: 9, limit: 5).map(\.id), Array(expected))
    }
}

@MainActor
final class CoverMemoryCacheTests: XCTestCase {
    func testLookupsServeTheNewestCoverUntilItIsRemoved() throws {
        let cache = CoverImageCache.shared
        let bookId = "cover-\(UUID().uuidString)"
        let key = CoverImageCache.cacheKey(bookId: bookId, imageTag: "tag")
        defer { cache.removeCover(bookId: bookId, imageTag: "tag") }
        XCTAssertNil(cache.cachedImage(forKey: key))

        for _ in 0 ..< 2 {
            let image = try XCTUnwrap(UIImage(data: DownloadFixtures.png(.red)))
            cache.store(image, forKey: key)
            XCTAssertTrue(cache.cachedImage(forKey: key) === image)
            XCTAssertNil(cache.cachedImage(bookId: bookId, imageTag: "other"))
        }
        cache.removeCover(bookId: bookId, imageTag: "tag")
        XCTAssertNil(cache.cachedImage(forKey: key))
    }

    func testLoadedCoverIsServedFromMemoryAndClearedWithTheCache() async throws {
        let cache = CoverImageCache.shared
        let bookId = "cover-\(UUID().uuidString)"
        let url = try writeArchive([EPUBFixtures.image("1.png")])
        let loaded = await cache.loadCover(bookId: bookId, imageTag: nil, localFileURL: url, remoteURL: nil)
        XCTAssertNotNil(loaded)
        XCTAssertTrue(cache.cachedImage(forKey: bookId) === loaded)
        cache.clearAll()
        XCTAssertNil(cache.cachedImage(forKey: bookId))
    }

    func testCoverInvalidatedDuringItsLoadIsNotCachedAgain() async throws {
        let cache = CoverImageCache.shared
        let url = try writeArchive([EPUBFixtures.image("1.png")])
        let invalidations: [(name: String, apply: (String) -> Void)] = [
            ("remove", { cache.removeCover(bookId: $0, imageTag: nil) }),
            ("clear", { _ in cache.clearAll() }),
        ]
        for (name, invalidate) in invalidations {
            let bookId = "cover-\(UUID().uuidString)"
            let gate = FirstCallGate()
            cache.didResolveCover = { _ in await gate.pass() }
            defer {
                cache.didResolveCover = { _ in }
                gate.release()
                cache.removeCover(bookId: bookId, imageTag: nil)
            }
            func load(from file: URL?) async -> UIImage? {
                await cache.loadCover(bookId: bookId, imageTag: nil, localFileURL: file, remoteURL: nil)
            }

            let stale = Task { await load(from: url) }
            await fulfillment(of: [gate.reached], timeout: 10)
            invalidate(bookId)
            gate.release()
            let staleImage = await stale.value

            XCTAssertNil(staleImage, "\(name): a cover that is no longer valid was delivered")
            XCTAssertNil(cache.cachedImage(forKey: bookId), "\(name): the late load filled the memory cache")
            let onDisk = await load(from: nil)
            XCTAssertNil(onDisk, "\(name): the late load filled the disk cache")

            let fresh = await load(from: url)
            XCTAssertNotNil(fresh)
            XCTAssertTrue(cache.cachedImage(forKey: bookId) === fresh, "\(name): a later load must be cached")
        }
    }

    func testLateLoadDoesNotReplaceANewerCover() async throws {
        let cache = CoverImageCache.shared
        let bookId = "cover-\(UUID().uuidString)"
        let url = try writeArchive([EPUBFixtures.image("1.png")])
        let newer = try XCTUnwrap(UIImage(data: DownloadFixtures.png(.blue)))
        let gate = FirstCallGate()
        cache.didResolveCover = { _ in await gate.pass() }
        defer {
            cache.didResolveCover = { _ in }
            gate.release()
            cache.removeCover(bookId: bookId, imageTag: nil)
        }

        let stale = Task { await cache.loadCover(bookId: bookId, imageTag: nil, localFileURL: url, remoteURL: nil) }
        await fulfillment(of: [gate.reached], timeout: 10)
        cache.store(newer, forKey: bookId)
        gate.release()
        let delivered = await stale.value

        XCTAssertTrue(delivered === newer, "the caller gets the cover that replaced the one it asked for")
        XCTAssertTrue(cache.cachedImage(forKey: bookId) === newer)
    }

    func testCoverRemovedDuringItsDiskWriteStaysRemoved() async throws {
        let cache = CoverImageCache.shared
        let image = try XCTUnwrap(UIImage(data: DownloadFixtures.png(.red)))
        for isRemoved in [false, true] {
            let bookId = "cover-\(UUID().uuidString)"
            defer { cache.removeCover(bookId: bookId, imageTag: nil) }
            let write = cache.storeOnDisk(image, forKey: bookId, generation: cache.generation)
            // No suspension in between, so the write cannot have been committed yet.
            if isRemoved {
                cache.removeCover(bookId: bookId, imageTag: nil)
            }
            await write.value
            let onDisk = await cache.loadCover(bookId: bookId, imageTag: nil, localFileURL: nil, remoteURL: nil)
            XCTAssertEqual(onDisk == nil, isRemoved)
        }
    }
}

@MainActor
final class LibraryStoreLifetimeTests: XCTestCase {
    func testReleasedStoreCancelsItsPendingTasks() throws {
        let harness = try DownloadHarness()
        defer { harness.tearDown() }
        func sleeper() -> Task<Void, Never> {
            Task { for await _ in AsyncStream(Void.self, { _ in }) {} }
        }
        let (backoff, push) = (sleeper(), sleeper())
        weak var released: LibraryStore?
        do {
            let store = LibraryStore(jellyfinClient: harness.client, downloadManager: harness.manager, inMemoryStore: true)
            released = store
            store.outboxBackoffTask = backoff
            store.progressPushDelayTasks[PendingRemoteMutationKey(
                serverId: "server", userId: "user", bookId: "item", field: .progress,
            )] = push
            XCTAssertFalse(backoff.isCancelled || push.isCancelled)
        }
        XCTAssertNil(released)
        XCTAssertTrue(backoff.isCancelled)
        XCTAssertTrue(push.isCancelled)
    }
}
