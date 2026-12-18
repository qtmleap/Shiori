import XCTest
import ShioriCore
@testable import Shiori

final class ShioriTests: XCTestCase {

    func testSampleEPUBGenerationAndMITLibraryParsing() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_sample_\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let spec = SampleEPUBGenerator.defaultSamples[0]
        try SampleEPUBGenerator.generateEPUB(spec: spec, at: tempURL)

        let document = try EPUBParser.open(url: tempURL)
        XCTAssertEqual(document.metadata.title, spec.title)
        XCTAssertEqual(document.metadata.author, spec.author)
        XCTAssertEqual(document.metadata.pageProgressionDirection, .rtl)
        XCTAssertTrue(document.metadata.isFixedLayout)
        XCTAssertEqual(document.pageCount, spec.pageCount)
        XCTAssertFalse(document.toc.isEmpty)

        XCTAssertNotNil(document.coverImage())
        XCTAssertNotNil(document.pageImage(at: 1))

        let widePages = document.detectWidePageIndices()
        XCTAssertTrue(widePages.contains(spec.pageCount - 2))
    }

    func testSpreadLayoutSingleCoverAndShift() {
        let standard = SpreadLayoutEngine.buildSlots(
            pageCount: 6,
            isDoublePage: true,
            singleCoverPage: true,
            spreadShift: false
        )
        XCTAssertEqual(standard.map(\.pageIndices), [[0], [1, 2], [3, 4], [5]])

        let rtlPair = standard[1].visualPair(direction: .rtl)
        XCTAssertEqual(rtlPair.right, 1)
        XCTAssertEqual(rtlPair.left, 2)

        let shifted = SpreadLayoutEngine.buildSlots(
            pageCount: 6,
            isDoublePage: true,
            singleCoverPage: true,
            spreadShift: true
        )
        XCTAssertEqual(shifted.map(\.pageIndices), [[0, 1], [2, 3], [4, 5]])
    }

    func testMarginCropDetectsWhiteBorders() {
        let size = CGSize(width: 400, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 80, y: 120, width: 240, height: 360))
        }

        let cropRect = ImageProcessor.shared.normalizedMarginCropRect(for: image)
        XCTAssertGreaterThan(cropRect.origin.x, 0.14)
        XCTAssertGreaterThan(cropRect.origin.y, 0.14)
        XCTAssertLessThan(cropRect.width, 0.72)
        XCTAssertLessThan(cropRect.height, 0.72)
    }

    @MainActor
    func testJellyfinURLNormalizationAndAuthHeader() {
        XCTAssertEqual(JellyfinClient.normalizeServerURL("192.168.1.50:8096/"), "http://192.168.1.50:8096")
        XCTAssertEqual(JellyfinClient.normalizeServerURL("https://jf.example.com///"), "https://jf.example.com")
        XCTAssertNil(JellyfinClient.normalizeServerURL("   "))

        let header = JellyfinClient.authorizationHeader(deviceId: "dev-123", deviceName: "iPad", token: "tok-999")
        XCTAssertTrue(header.contains("Client=\"Shiori\""))
        XCTAssertTrue(header.contains("DeviceId=\"dev-123\""))
        XCTAssertTrue(header.contains("Token=\"tok-999\""))
    }

    func testSeriesAndVolumeInference() {
        XCTAssertEqual(MangaItem.inferSeriesName(from: "栞の旅路 第1巻"), "栞の旅路")
        XCTAssertEqual(MangaItem.inferVolumeNumber(from: "栞の旅路 第12巻"), 12)
        XCTAssertEqual(MangaItem.inferSeriesName(from: "Dune Vol. 3"), "Dune")
        XCTAssertEqual(MangaItem.inferVolumeNumber(from: "Dune Vol. 3"), 3)
        XCTAssertEqual(MangaItem.inferSeriesName(from: "あいうら(1) (角川コミックス・エース・エクストラ)"), "あいうら")
        XCTAssertEqual(MangaItem.inferVolumeNumber(from: "あいうら(6) (角川コミックス・エース・エクストラ)"), 6)
        XCTAssertEqual(MangaItem.inferSeriesName(from: "１Ｆの騎士　１巻 (ＦＵＺコミックス)"), "１Ｆの騎士")
        XCTAssertEqual(MangaItem.inferVolumeNumber(from: "１Ｆの騎士　２巻 (ＦＵＺコミックス)"), 2)
    }

    func testReaderInteractionModesTapZones() {
        // Kindle RTL: top strip toggles HUD; generous 72% left/center advances; right 28% goes back
        XCTAssertEqual(ReaderInteractionMode.kindle.tapAction(normalizedX: 0.5, normalizedY: 0.1, direction: .rtl), .toggleHUD)
        XCTAssertEqual(ReaderInteractionMode.kindle.tapAction(normalizedX: 0.5, normalizedY: 0.5, direction: .rtl), .nextPage)
        XCTAssertEqual(ReaderInteractionMode.kindle.tapAction(normalizedX: 0.85, normalizedY: 0.5, direction: .rtl), .previousPage)
        XCTAssertEqual(ReaderInteractionMode.kindle.recommendedTransition, .slide)

        // Kindle LTR: right/center 72% advances; left 28% goes back
        XCTAssertEqual(ReaderInteractionMode.kindle.tapAction(normalizedX: 0.5, normalizedY: 0.5, direction: .ltr), .nextPage)
        XCTAssertEqual(ReaderInteractionMode.kindle.tapAction(normalizedX: 0.15, normalizedY: 0.5, direction: .ltr), .previousPage)

        // iBunkoS RTL: 28% / 44% / 28%
        XCTAssertEqual(ReaderInteractionMode.iBunkoS.tapAction(normalizedX: 0.25, normalizedY: 0.5, direction: .rtl), .nextPage)
        XCTAssertEqual(ReaderInteractionMode.iBunkoS.tapAction(normalizedX: 0.5, normalizedY: 0.5, direction: .rtl), .toggleHUD)
        XCTAssertEqual(ReaderInteractionMode.iBunkoS.tapAction(normalizedX: 0.75, normalizedY: 0.5, direction: .rtl), .previousPage)

        // Books RTL: wider 56% center HUD zone (0.25 is still HUD, 0.18 advances)
        XCTAssertEqual(ReaderInteractionMode.books.tapAction(normalizedX: 0.25, normalizedY: 0.5, direction: .rtl), .toggleHUD)
        XCTAssertEqual(ReaderInteractionMode.books.tapAction(normalizedX: 0.18, normalizedY: 0.5, direction: .rtl), .nextPage)
        XCTAssertEqual(ReaderInteractionMode.books.tapAction(normalizedX: 0.85, normalizedY: 0.5, direction: .rtl), .previousPage)
    }

    @MainActor
    func testSwiftDataStorePersistsBooksBookmarksAndFolders() throws {
        let store = try ShioriSwiftDataStore(inMemory: true)
        let book = MangaItem(
            id: "jf-123",
            title: "ゆるキャン△ １巻",
            seriesName: "ゆるキャン△",
            volumeNumber: 1,
            author: "あfろ",
            source: .jellyfin,
            jellyfinItemId: "123",
            currentPage: 14,
            totalPages: 181,
            genres: ["日常"],
            publicationYear: 2015
        )
        store.upsertBooksBatch([book])
        let fetched = store.fetchAllBooks()
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.title, "ゆるキャン△ １巻")
        XCTAssertEqual(fetched.first?.currentPage, 14)
        XCTAssertEqual(fetched.first?.publicationYear, 2015)

        let mark = ShioriBookmark(bookId: "jf-123", bookTitle: "ゆるキャン△ １巻", pageIndex: 14, totalPages: 181, note: "富士山")
        store.upsertBookmark(mark)
        XCTAssertEqual(store.fetchAllBookmarks().first?.note, "富士山")

        let folder = JellyfinBaseItem(id: "folder-1", name: "Books", type: "CollectionFolder", collectionType: "books", isFolder: true)
        store.saveJellyfinFolder(serverId: "srv-1", parentId: "ROOT", items: [folder])
        let cachedFolders = store.fetchCachedJellyfinFolder(serverId: "srv-1", parentId: "ROOT")
        XCTAssertEqual(cachedFolders.count, 1)
        XCTAssertEqual(cachedFolders.first?.name, "Books")
    }
}
