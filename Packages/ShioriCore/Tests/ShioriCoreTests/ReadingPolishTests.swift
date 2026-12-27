import LocalAuthentication
@testable import ShioriCore
import XCTest

@MainActor
final class BookmarkPrecisionTests: LibrarySandboxTestCase {
    private let book = MangaItem(id: "novel", title: "Novel", totalPages: 10)

    private func add(
        _ store: LibraryStore,
        id: String? = nil,
        page: Int = 2,
        progress: Double? = nil,
        note: String,
        title: String? = nil,
    ) {
        store.upsertBookmark(
            existingId: id, book: book, pageIndex: page, totalPages: 10, chapterTitle: title, chapterProgress: progress,
            note: note, ribbonColor: .indigo,
        )
    }

    func testTextChapterHoldsSeveralBookmarksThatSurviveARelaunch() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [book]))
        let store = await sandbox.launchAndLoad()
        for (progress, note) in [(0.75, "late"), (0.25, "early"), (0.0, "start")] {
            add(store, progress: progress, note: note)
        }
        add(store, page: 1, note: "previous page")
        await store.flushPendingWrites()

        for library in await [store, sandbox.launchAndLoad()] {
            XCTAssertEqual(library.bookmarks(for: "novel").map(\.note), ["previous page", "start", "early", "late"])
            let readingState = library.readingState
            // The reader matches by the page a position falls on.
            func mark(onHalf half: Int) -> ShioriBookmark? {
                readingState.bookmark(forBookId: "novel", pageIndex: 2) { Int(($0.chapterProgress ?? 0) * 2) == half }
            }
            XCTAssertEqual(mark(onHalf: 0)?.note, "start")
            XCTAssertEqual(mark(onHalf: 1)?.note, "late")
            XCTAssertNil(readingState.bookmark(forBookId: "novel", pageIndex: 2) { _ in false })
            XCTAssertNil(readingState.bookmark(forBookId: "novel", pageIndex: 3) { _ in true })
            XCTAssertNil(readingState.bookmark(forBookId: "other", pageIndex: 2) { _ in true })
        }
    }

    func testEditingByIdKeepsThePosition() async throws {
        let sandbox = try makeSandbox()
        try await sandbox.seed(.init(books: [book]))
        let store = await sandbox.launchAndLoad()
        add(store, page: 3, note: "right page of the spread", title: "Chapter")
        let id = try XCTUnwrap(store.bookmark(for: "novel", pageIndex: 3)).id

        // A spread is edited under the index of its first page.
        add(store, id: id, page: 2, note: "edited", title: "Other")
        XCTAssertEqual(store.bookmarks.count, 1)
        let edited = try XCTUnwrap(store.bookmark(for: "novel", pageIndex: 3))
        XCTAssertEqual([edited.id, edited.note, edited.chapterTitle], [id, "edited", "Chapter"])

        // An image page has one bookmark; text positions are left alone.
        add(store, page: 3, note: "again")
        XCTAssertEqual(store.bookmarks.map(\.note), ["again"])
        add(store, page: 3, progress: 0.5, note: "text")
        add(store, page: 3, note: "image")
        XCTAssertEqual(store.bookmarks(for: "novel").map(\.note), ["image", "text"])
        // An unknown ID creates a bookmark.
        add(store, id: "gone", page: 5, progress: 7, note: "new")
        XCTAssertEqual(store.bookmark(for: "novel", pageIndex: 5)?.chapterProgress, 1, "clamped")
    }

    func testLabelsAndDecodingOfOlderBookmarks() throws {
        var mark = ShioriBookmark(bookId: "b", bookTitle: "B", pageIndex: 4, totalPages: 10)
        XCTAssertNil(mark.chapterProgress)
        XCTAssertEqual(mark.pageLabel, "P.5 / 10")
        mark.chapterProgress = 0.426
        XCTAssertEqual(mark.pageLabel, "P.5 (43%)")
        XCTAssertEqual(try JSONDecoder().decode(ShioriBookmark.self, from: JSONEncoder().encode(mark)), mark)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mark)) as? [String: Any])
        json["chapterProgress"] = nil
        let old = try JSONDecoder().decode(ShioriBookmark.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.chapterProgress)
    }
}

final class ReaderPolishTests: XCTestCase {
    func testPresetsKeepTheirStoredNamesAndShowNeutralLabels() throws {
        XCTAssertEqual(ReaderInteractionMode.allCases.map(\.rawValue), ["iBunkoS", "kindle", "books"])
        for mode in ReaderInteractionMode.allCases {
            let stored = try JSONDecoder().decode([ReaderInteractionMode].self, from: Data("[\"\(mode.rawValue)\"]".utf8))
            XCTAssertEqual(stored, [mode])
            let label = mode.label.lowercased()
            XCTAssertFalse(label.isEmpty)
            for brand in ["ibunko", "kindle", "books", "apple", "amazon"] {
                XCTAssertFalse(label.contains(brand), label)
            }
        }
        XCTAssertEqual(Set(ReaderInteractionMode.allCases.map(\.label)).count, 3)
    }

    func testNewInstallsFollowTheSystemAndExistingChoicesStay() throws {
        XCTAssertEqual(ReaderSettings().shelfAppearance, .system)
        let stored = try JSONEncoder().encode(ReaderSettings(shelfAppearance: .maple))
        XCTAssertEqual(try JSONDecoder().decode(ReaderSettings.self, from: stored).shelfAppearance, .maple)
    }

    func testPercentIsHundredOnlyForFinishedBooks() {
        let table = [
            (0.0, false, 0), (-1, false, 0), (.nan, false, 0), (0.0001, false, 1), (0.004, false, 1), (0.126, false, 13),
            (0.5, false, 50), (0.9999, false, 99), (1, false, 99), (.infinity, false, 99), (0, true, 100), (.nan, true, 100),
        ]
        for (progress, isCompleted, expected) in table {
            XCTAssertEqual(
                ReadingProgressMath.displayPercent(progress: progress, isCompleted: isCompleted), expected,
                "\(progress), \(isCompleted)",
            )
        }
    }

    @MainActor
    func testNextVolumeFollowsTheSeriesOrder() {
        func volume(_ id: String, _ number: Double?, series: String = "Series") -> MangaItem {
            MangaItem(id: id, title: "\(series) \(id)", seriesName: series, volumeNumber: number)
        }
        let catalog = CatalogStore()
        let books = [
            volume("v10", 10), volume("v2", 2), volume("v1", 1), volume("v2-color", 2), volume("v2.5", 2.5),
            volume("other", 3, series: "Other"),
        ]
        catalog.replaceAll(books, rebuildSynchronously: true)
        var visited: [String] = []
        var current: MangaItem? = books[2]
        while let book = current, visited.count < 10 {
            visited.append(book.id)
            current = catalog.nextVolume(after: book)
        }
        XCTAssertEqual(visited.count, 4)
        XCTAssertEqual(visited.first, "v1")
        XCTAssertEqual(Array(visited.suffix(2)), ["v2.5", "v10"])
        XCTAssertEqual(catalog.nextVolume(after: books[3])?.id, "v2.5", "not another edition of the same volume")
        XCTAssertNil(catalog.nextVolume(after: books[0]))
        XCTAssertNil(catalog.nextVolume(after: books[5]))
        XCTAssertNil(catalog.nextVolume(after: volume("absent", 1)))
    }
}

/// P1-5
@MainActor
final class AppLockFailClosedTests: XCTestCase {
    private final class SwitchableAuthenticator: BiometricAuthEvaluating {
        let biometryType = LABiometryType.none
        var reason: String? = "no passcode"
        private(set) var evaluations = 0

        func unavailableReason() -> String? {
            reason
        }

        func evaluate(reason _: String) async throws -> Bool {
            evaluations += 1
            return true
        }
    }

    func testLockWithoutAnyMeansToAuthenticateStaysClosed() async throws {
        let suite = "lock-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "shiori.lock.enabled")
        let authenticator = SwitchableAuthenticator()
        func launch() -> AppLockManager {
            AppLockManager(authenticator: authenticator, defaults: defaults, clearLegacyPasscode: {})
        }
        let lock = launch()
        XCTAssertFalse(lock.isAuthUnavailable)

        for _ in 0 ..< 2 {
            await lock.unlock()
            XCTAssertTrue(lock.isLocked)
            XCTAssertTrue(lock.isAuthUnavailable)
            XCTAssertEqual(lock.authUnavailableReason, "no passcode")
            XCTAssertEqual(lock.lastAuthError, "no passcode")
            XCTAssertFalse(lock.isAuthenticating)
        }
        XCTAssertEqual(authenticator.evaluations, 0)
        let isDisabled = await lock.setLockEnabled(false)
        XCTAssertFalse(isDisabled)
        XCTAssertTrue(launch().isLocked)

        // The user set a passcode and came back.
        authenticator.reason = nil
        await lock.unlock()
        XCTAssertFalse(lock.isLocked)
        XCTAssertFalse(lock.isAuthUnavailable)
        XCTAssertNil(lock.lastAuthError)
        XCTAssertTrue(lock.isLockEnabled)
    }

    func testLockIsTurnedOffAfterTheDataWasErased() async throws {
        let suite = "lock-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "shiori.lock.enabled")
        let lock = AppLockManager(authenticator: SwitchableAuthenticator(), defaults: defaults, clearLegacyPasscode: {})
        await lock.unlock()
        lock.disableLockAfterDataWipe()
        XCTAssertFalse(lock.isLocked || lock.isLockEnabled || lock.isAuthUnavailable)
        XCTAssertNil(lock.lastAuthError)
        XCTAssertFalse(defaults.bool(forKey: "shiori.lock.enabled"))
    }
}
