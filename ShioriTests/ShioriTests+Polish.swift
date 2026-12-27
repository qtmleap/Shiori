@testable import Shiori
import ShioriCore
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@MainActor
final class PolishTests: XCTestCase {
    // MARK: - PDF import

    func testPDFFilesAreAcceptedFromOtherAppsAndThePicker() throws {
        for name in ["book.pdf", "BOOK.PDF"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            XCTAssertEqual(IncomingFileRoute(url: url), .importBook, name)
        }
        XCTAssertEqual(try IncomingFileRoute(url: XCTUnwrap(URL(string: "https://example.com/book.pdf"))), .ignore)
        XCTAssertTrue(LocalBookImportTypes.allowedContentTypes.contains(.pdf))

        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        XCTAssertTrue(types.contains { ($0["LSItemContentTypes"] as? [String]) == [UTType.pdf.identifier] })
    }

    func testTheLaunchScreenUsesTheSystemBackground() throws {
        let launchScreen = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        XCTAssertTrue(launchScreen.isEmpty)
    }

    // MARK: - Series labels

    func testResumeLabelNamesTheVolume() {
        XCTAssertEqual(
            SeriesResumeLabel.text(volumeNumber: 5, isStarted: true), String(localized: "続きを読む・第\("5")巻"),
        )
        XCTAssertEqual(
            SeriesResumeLabel.text(volumeNumber: 2, isStarted: false), String(localized: "\("2")巻から読む"),
        )
        XCTAssertTrue(SeriesResumeLabel.text(volumeNumber: 12.5, isStarted: true).contains("12.5"))
    }

    func testResumeLabelWithoutAUsableVolumeNumber() {
        for number in [nil, -1, .nan, .infinity, 1e300] as [Double?] {
            XCTAssertEqual(SeriesResumeLabel.text(volumeNumber: number, isStarted: true), String(localized: "続きから読む"))
            XCTAssertEqual(SeriesResumeLabel.text(volumeNumber: number, isStarted: false), String(localized: "最初から読む"))
        }
    }

    func testPlaceholderCoverSeparatesTheVolumeFromTheTitle() {
        let split = PlaceholderCoverCaption(bookTitle: "FX 戦士くるみちゃん 2")
        XCTAssertEqual(split.title, "FX 戦士くるみちゃん")
        XCTAssertEqual(split.volume, "2")

        let sample = PlaceholderCoverCaption(bookTitle: "栞の旅路 第1巻")
        XCTAssertEqual(sample.title, "栞の旅路")
        XCTAssertEqual(sample.volume, "1")

        let single = PlaceholderCoverCaption(bookTitle: "三日間の幸福")
        XCTAssertEqual(single.title, "三日間の幸福")
        XCTAssertNil(single.volume)
    }

    // MARK: - Directory search

    func testDirectoryResultsAreOnlyComputedAgainForANewKey() {
        let cache = DirectoryQueryCache<String, Int>()
        var computations = 0
        func value(_ key: String) -> Int {
            cache.value(for: key) {
                computations += 1
                return key.count
            }
        }
        XCTAssertEqual([value("ab"), value("ab"), value("abc"), value("abc")], [2, 2, 3, 3])
        XCTAssertEqual(computations, 2)
    }

    // MARK: - Keyboard

    func testTabShortcutsAreNumberedLikeTheTabs() {
        XCTAssertEqual(RootTabShortcut.allCases.map(\.rawValue), [0, 1, 2, 3])
        XCTAssertEqual(RootTabShortcut.allCases.map(\.key.character), ["1", "2", "3", "4"])
    }

    // MARK: - Sample books

    func testSampleBooksCanBeOpenedAndAreReportedOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("samples-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(restorePersistedSession: false),
            downloadManager: DownloadManager(booksDirectory: directory),
            inMemoryStore: true,
        )
        await store.waitUntilLoaded()
        XCTAssertFalse(store.hasReadableSampleBooks)

        let toasts = AppToastCenter()
        let isAvailable = await store.addSampleBooks(reportingTo: toasts)
        XCTAssertTrue(isAvailable)
        XCTAssertTrue(store.hasReadableSampleBooks)
        XCTAssertEqual(toasts.toast?.message, SampleBooksFeedback.result(isAvailable: true).message)
        XCTAssertEqual(toasts.toast?.isError, false)

        let count = store.books.count
        await store.addSampleBooks(reportingTo: nil)
        XCTAssertEqual(store.books.count, count, "Trying them again adds no duplicates")

        let sample = try XCTUnwrap(store.books.first { $0.source == .sample })
        try FileManager.default.removeItem(at: XCTUnwrap(store.downloadManager.localURL(for: sample)))
        XCTAssertFalse(store.hasReadableSampleBooks, "A sample without its file is not reported as added")
    }

    // MARK: - Tip jar

    private final class FakeTipService: TipStoreService {
        var productsResult: Result<[TipProduct], any Error> = .success([])
        var purchaseResult: Result<TipPurchaseOutcome, any Error> = .success(.purchased)
        var restoreResult: Result<Bool?, any Error> = .success(false)

        func products() async throws -> [TipProduct] { try productsResult.get() }
        func purchase(_: TipProductID) async throws -> TipPurchaseOutcome { try purchaseResult.get() }
        func restore() async throws -> Bool? { try restoreResult.get() }
    }

    private func tip(_ id: TipProductID) -> TipProduct {
        TipProduct(id: id, name: id.rawValue, price: "¥100")
    }

    func testTipProductIDsMatchAppStoreConnect() {
        XCTAssertEqual(
            TipProductID.allIDs,
            ["jp.qleap.shiori.tip.coffee", "jp.qleap.shiori.tip.book", "jp.qleap.shiori.tip.shelf"],
        )
    }

    func testTipsAreListedFromSmallestToLargest() async {
        let service = FakeTipService()
        service.productsResult = .success([tip(.shelf), tip(.coffee), tip(.book)])
        let store = TipJarStore(service: service)
        XCTAssertEqual(store.catalog, .loading)
        await store.load()
        XCTAssertEqual(store.catalog, .available([tip(.coffee), tip(.book), tip(.shelf)]))
    }

    func testMissingProductsAreUnavailableUntilARetrySucceeds() async {
        let service = FakeTipService()
        let store = TipJarStore(service: service)
        await store.load()
        XCTAssertEqual(store.catalog, .unavailable)
        service.productsResult = .failure(URLError(.notConnectedToInternet))
        await store.load()
        XCTAssertEqual(store.catalog, .unavailable)
        service.productsResult = .success([tip(.book)])
        await store.load()
        XCTAssertEqual(store.catalog, .available([tip(.book)]))
    }

    func testEveryPurchaseOutcomeIsToldExceptACancellation() async {
        let service = FakeTipService()
        let store = TipJarStore(service: service)
        func message(_ result: Result<TipPurchaseOutcome, any Error>) async -> TipJarStore.Message? {
            service.purchaseResult = result
            let message = await store.purchase(.coffee)
            XCTAssertFalse(store.isBusy)
            return message
        }
        let purchased = await message(.success(.purchased))
        XCTAssertEqual(purchased, .init(text: String(localized: "応援ありがとうございます！")))
        let pending = await message(.success(.pending))
        XCTAssertEqual(pending, .init(text: String(localized: "購入は承認待ちです")))
        let unverified = await message(.success(.unverified))
        XCTAssertEqual(unverified?.isError, true)
        let failed = await message(.failure(URLError(.timedOut)))
        XCTAssertEqual(failed?.isError, true)
        let cancelled = await message(.success(.cancelled))
        XCTAssertNil(cancelled)
    }

    func testRestoreTellsWhetherAnythingWasFound() async {
        let service = FakeTipService()
        let store = TipJarStore(service: service)
        let nothing = await store.restore()
        XCTAssertEqual(nothing, .init(text: String(localized: "復元できる購入はありません")))
        service.restoreResult = .success(true)
        let restored = await store.restore()
        XCTAssertEqual(restored, .init(text: String(localized: "購入を復元しました")))
        service.restoreResult = .success(nil)
        let cancelled = await store.restore()
        XCTAssertNil(cancelled)
        XCTAssertFalse(store.isBusy)
    }
}
