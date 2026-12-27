@testable import ShioriCore
import XCTest

@MainActor
final class JellyfinProgressSyncTests: MockDeviceTestCase {
    private func iso(_ date: Date) -> String {
        JellyfinDateCoding.format(date)
    }

    func testEPUBInProgressPushUses1e7ScaleAndNeverCallsDeletePlayedItems() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: [MockDevice.book("1", server: server)])
        device.signIn()

        device.store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
        await device.store.flushPendingWrites()

        // Exactly one request, although both the immediate push and the flush picked the edit up.
        XCTAssertEqual(server.writes.map(\.endpoint), ["UserData"])
        let update = try XCTUnwrap(server.progressPosts.first?.update)
        XCTAssertEqual(update.playbackPositionTicks, 1_000_000)
        XCTAssertEqual(update.played, false)
        XCTAssertNotNil(JellyfinDateCoding.parse(update.lastPlayedDate))
        XCTAssertEqual(try XCTUnwrap(server.item("1")?.userData.playedPercentage), 10.0, accuracy: 1e-9)
        XCTAssertTrue(device.store.pendingRemoteMutations.isEmpty)
        XCTAssertTrue(device.persistedOutbox.isEmpty)
    }

    func testComicCBZPushAndPullUsePageIndexTimes10000AndResolveOnDownload() async throws {
        let server = makeServer(["1": .init(fileExtension: "cbz")])
        let deviceA = try await makeDevice(server, books: [MockDevice.book("1", server: server, totalPages: 50, ext: "cbz")])
        deviceA.signIn()
        deviceA.store.updateReadingProgress(bookId: "jf-1", currentPage: 12, totalPages: 50)
        await deviceA.store.flushPendingWrites()
        XCTAssertEqual(server.item("1")?.ticks, 120_000)

        let deviceB = try await makeDevice(server)
        deviceB.signIn()
        guard case .completed = await deviceB.store.reconcileJellyfinLibrary() else { return XCTFail("sync failed") }
        let id = MockDevice.syncedBookId("1")
        let pulled = try XCTUnwrap(deviceB.store.book(id: id))
        XCTAssertEqual(pulled.syncedPositionTicks, 120_000)
        XCTAssertNil(pulled.syncedProgressRatio)
        XCTAssertFalse(pulled.isUnread)
        XCTAssertEqual(pulled.remoteRunTimeTicks, 10_000_000)

        deviceB.store.recordOpenedBookMetadata(bookId: id, totalPages: 50, direction: .rtl, isImageBook: true)
        let resolved = try XCTUnwrap(deviceB.store.book(id: id))
        XCTAssertEqual(resolved.currentPage, 12)
        XCTAssertEqual(resolved.chapterProgress, 0)
        XCTAssertNil(resolved.syncedPositionTicks)
        XCTAssertEqual(deviceB.store.readingState(for: id).currentPage, 12)
    }

    func testTickInverseRoundTripHasZeroOffByOneAcrossOddPageCounts() {
        for ext in ["epub", "cbz"] {
            for totalPages in [1, 7, 37, 99, 100, 333, 500] {
                for page in 0 ..< totalPages {
                    let ticks = ReadingProgressMath.jellyfinTicks(for: JellyfinTickEncodeInput(
                        currentPage: page,
                        totalPages: totalPages,
                        fileExtension: ext,
                    ))
                    var book = MangaItem(title: "Book", fileExtension: ext)
                    book.syncedPositionTicks = ticks
                    book.resolveSyncedProgressIfNeeded(totalPages: totalPages, isImageBook: false)
                    XCTAssertEqual(book.currentPage, page, "\(ext) \(page)/\(totalPages)")
                    XCTAssertEqual(book.chapterProgress, 0, "\(ext) \(page)/\(totalPages)")
                }
            }
        }

        let midChapter = ReadingProgressMath.jellyfinTicks(for: JellyfinTickEncodeInput(
            currentPage: 3,
            totalPages: 10,
            chapterProgress: 0.5,
            fileExtension: "epub",
        ))
        for isImageBook in [false, true] {
            var book = MangaItem(title: "Book")
            book.syncedPositionTicks = midChapter
            book.resolveSyncedProgressIfNeeded(totalPages: 10, isImageBook: isImageBook)
            XCTAssertEqual(book.currentPage, 3)
            XCTAssertEqual(book.chapterProgress, isImageBook ? 0 : 0.5, accuracy: 1e-6)
        }
    }

    func testLegacyOversizedTicksAndImplausiblePlayedPercentageHandledSafely() {
        func decode(ticks: Int64?, percentage: Double?) -> JellyfinDecodedProgress {
            ReadingProgressMath.decodeJellyfinProgress(
                userData: JellyfinUserData(playbackPositionTicks: ticks, playedPercentage: percentage),
                fileExtension: "epub",
                runTimeTicks: 10_000_000,
            )
        }
        XCTAssertEqual(decode(ticks: nil, percentage: 10000), .none)
        XCTAssertEqual(decode(ticks: 4_500_000_000, percentage: 45000), .ratio(0.45))
        XCTAssertEqual(decode(ticks: 20_000_000_000, percentage: 50), .none)
        XCTAssertEqual(decode(ticks: 0, percentage: 25), .ratio(0.25))
    }

    func testCompletionUsesSingleUserDataPostWithZeroTicksAndStickyCompletion() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: [MockDevice.book("1", server: server)])
        device.signIn()
        let store = device.store

        store.updateReadingProgress(bookId: "jf-1", currentPage: 99, totalPages: 100)
        await store.flushPendingWrites()
        XCTAssertEqual(server.writes.map(\.endpoint), ["UserData"])
        XCTAssertEqual(server.writes.last?.update?.played, true)
        XCTAssertEqual(server.writes.last?.update?.playbackPositionTicks, 0)

        store.updateReadingProgress(bookId: "jf-1", currentPage: 5, totalPages: 100)
        await store.flushPendingWrites()
        XCTAssertEqual(store.book(id: "jf-1")?.isCompleted, true)
        XCTAssertEqual(store.book(id: "jf-1")?.currentPage, 5)
        XCTAssertEqual(server.writes.map(\.endpoint), ["UserData", "UserData"])
        XCTAssertEqual(server.writes.last?.update?.played, true)
        XCTAssertEqual(server.writes.last?.update?.playbackPositionTicks, 500_000)

        store.markAsUnread(bookId: "jf-1")
        await store.flushPendingWrites()
        XCTAssertEqual(store.book(id: "jf-1")?.isUnread, true)
        XCTAssertEqual(store.readingState(for: "jf-1").isUnread, true)
        XCTAssertEqual(server.writes.map { "\($0.method) \($0.endpoint)" }.last, "DELETE PlayedItems")
        XCTAssertEqual(server.writes.count, 3)
        XCTAssertEqual(server.item("1")?.played, false)
        XCTAssertEqual(device.persistedBook("jf-1")?.isUnread, true)
    }

    func testPerBookSerializationSurvivesSessionSwitchABA() async throws {
        let server = makeServer(["1": .init()])
        let device = try await makeDevice(server, books: [MockDevice.book("1", server: server)])
        let store = device.store
        device.signIn()
        server.hold("UserData")
        store.updateReadingProgress(bookId: "jf-1", currentPage: 10, totalPages: 100)
        try await waitUntil { server.progressPosts.count == 1 }
        // Queued behind the slow request with the first login's epoch.
        store.toggleFavorite(bookId: "jf-1")

        device.signIn(userId: "user-2")
        device.signIn()
        XCTAssertEqual(device.client.mutationTails.count, 1)
        store.updateReadingProgress(bookId: "jf-1", currentPage: 20, totalPages: 100)
        let flush = Task { await store.flushPendingWrites() }
        try await waitUntil { store.activeOutboxFlush != nil }
        try await store.writer?.flush()
        XCTAssertEqual(server.writes.count, 1, "nothing may overtake the request in flight")

        server.release()
        await flush.value
        XCTAssertEqual(server.progressPosts.map(\.update?.playbackPositionTicks), [1_000_000, 2_000_000])
        XCTAssertEqual(server.item("1")?.ticks, 2_000_000)
        XCTAssertEqual(server.item("1")?.isFavorite, true)
        XCTAssertEqual(server.writes.filter { $0.endpoint == "FavoriteItems" }.count, 1, "the old login's attempt was aborted")
        XCTAssertTrue(store.pendingRemoteMutations.isEmpty)
        try await waitUntil { device.client.mutationTails.isEmpty }
    }

    func testPullReconciliationPreservesTimestampProvenanceAndConservativeUndatedCompletion() async throws {
        let readAt = Date(timeIntervalSince1970: 1_700_000_000)
        let server = makeServer([
            "new": .init(ticks: 4_000_000),
            "unread": .init(played: true),
            "read": .init(played: true),
            "older": .init(ticks: 9_000_000, lastPlayedDate: iso(readAt.addingTimeInterval(-60))),
            "newer": .init(ticks: 9_000_000, lastPlayedDate: iso(readAt.addingTimeInterval(60))),
            "zeroed": .init(),
        ])
        let books = ["unread", "read", "older", "newer", "zeroed"].map { id in
            var book = MockDevice.book(id, server: server)
            if id != "unread" {
                (book.currentPage, book.lastReadDate) = (30, readAt)
            }
            return book
        }
        let device = try await makeDevice(server, books: books)
        device.signIn()
        guard case .completed = await device.store.reconcileJellyfinLibrary() else { return XCTFail("sync failed") }
        func book(_ id: String) throws -> MangaItem {
            try XCTUnwrap(device.store.book(id: id == "new" ? MockDevice.syncedBookId(id) : "jf-\(id)"))
        }

        XCTAssertEqual(try XCTUnwrap(book("new").syncedProgressRatio), 0.4, accuracy: 1e-9)
        XCTAssertNil(try book("new").lastReadDate, "an undated position must not look freshly read")
        XCTAssertTrue(try book("unread").isCompleted)
        XCTAssertNil(try book("unread").lastReadDate)
        XCTAssertFalse(try book("read").isCompleted)
        XCTAssertEqual(try book("read").currentPage, 30)
        XCTAssertEqual(try book("older").currentPage, 30)
        XCTAssertEqual(try book("newer").currentPage, 90)
        XCTAssertEqual(try book("newer").lastReadDate, readAt.addingTimeInterval(60))
        XCTAssertEqual(try book("zeroed").currentPage, 30)
        XCTAssertTrue(server.writes.isEmpty)

        guard case let .completed(second) = await device.store.reconcileJellyfinLibrary() else { return XCTFail("sync failed") }
        XCTAssertEqual(second.updated, 0, "an unchanged listing must not rewrite rows")
    }

    func testRecordOpenedBookMetadataDoesNotUncompleteOrPush() async throws {
        let server = makeServer(["1": .init(played: true)])
        let device = try await makeDevice(server)
        device.signIn()
        _ = await device.store.reconcileJellyfinLibrary()
        let id = MockDevice.syncedBookId("1")
        let before = server.calls.count

        device.store.recordOpenedBookMetadata(bookId: id, totalPages: 80, direction: .rtl)
        await device.store.flushPendingWrites()

        let book = try XCTUnwrap(device.store.book(id: id))
        XCTAssertTrue(book.isCompleted)
        XCTAssertNil(book.lastReadDate)
        XCTAssertEqual(book.totalPages, 80)
        XCTAssertEqual(book.preferredDirection, .rtl)
        XCTAssertTrue(device.store.history.isEmpty)
        XCTAssertTrue(device.store.pendingRemoteMutations.isEmpty)
        XCTAssertEqual(server.calls.count, before)
        XCTAssertEqual(device.persistedBook(id)?.totalPages, 80)
    }
}
