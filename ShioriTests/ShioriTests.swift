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
        XCTAssertEqual(MangaItem.inferSeriesName(from: "女の解体新書 2"), "女の解体新書")
        XCTAssertEqual(MangaItem.inferSeriesName(from: "中学性日記 ： 4"), "中学性日記")
        XCTAssertEqual(MangaItem.inferSeriesName(from: "2集 優し異世界へようこそ"), "優し異世界へようこそ")
        XCTAssertEqual(MangaItem.stripPublisherSuffixes(from: "FX戦士くるみちゃん　1 (MFコミックス)"), "FX戦士くるみちゃん 1")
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

    @MainActor
    func testAuthorNormalizationSplittingAndGrouping() {
        // Space & full-width & NFD variants share the same canonical grouping key
        XCTAssertEqual(MangaItem.authorGroupingKey(for: "土橋 真二郎"), MangaItem.authorGroupingKey(for: "土橋真二郎"))
        XCTAssertEqual(MangaItem.authorGroupingKey(for: "て\u{3099}らうえあ"), MangaItem.authorGroupingKey(for: "でらうえあ"))
        XCTAssertEqual(MangaItem.authorGroupingKey(for: "あｆろ"), MangaItem.authorGroupingKey(for: "あfろ"))

        // Co-author splitting preserves Western middle dots ("・")
        XCTAssertEqual(MangaItem.parseAuthors(from: "倉田英之, スタジオオルフェ"), ["倉田英之", "スタジオオルフェ"])
        XCTAssertEqual(MangaItem.parseAuthors(from: "きづきあきら＋サトウナンキ"), ["きづきあきら", "サトウナンキ"])
        XCTAssertEqual(MangaItem.parseAuthors(from: "ヒロ 前田, テッド 寺倉, ロス・タロック"), ["ヒロ 前田", "テッド 寺倉", "ロス・タロック"])
        XCTAssertEqual(MangaItem.parseAuthors(from: "Ｇ・Ｋ・チェスタトン"), ["G・K・チェスタトン"])

        // Trailing parenthetical publisher notes stripped
        XCTAssertEqual(MangaItem.parseAuthors(from: "三秋縋（メディアワークス文庫「三日間の幸福」）"), ["三秋縋"])

        // Book titles and magazine issues rejected as authors
        XCTAssertEqual(MangaItem.parseAuthors(from: "COMIC BAVEL (コミックバベル) 2022年1月号【Kindle Special Version】 [雑誌]"), [])
        XCTAssertEqual(MangaItem.parseAuthors(from: "かくれんぼ", bookTitle: "かくれんぼ"), [])
        XCTAssertEqual(MangaItem.parseAuthors(from: "らぶりー 第2話 無口な彼女【フルカラー】", bookTitle: "らぶりー 第2話 無口な彼女【フルカラー】"), [])

        // Grouping merges space variants into one group and duplicates co-authored books under both authors
        let store = LibraryStore(jellyfinClient: JellyfinClient(), downloadManager: DownloadManager(), inMemoryStore: true)
        let books = [
            MangaItem(id: "1", title: "本A", author: "土橋 真二郎"),
            MangaItem(id: "2", title: "本B", author: "土橋 真二郎"),
            MangaItem(id: "3", title: "本C", author: "土橋真二郎"),
            MangaItem(id: "4", title: "本D", author: "倉田英之, スタジオオルフェ")
        ]
        let groups = store.groupBooks(books, by: .author)
        let dobashi = groups.first { $0.name == "土橋 真二郎" }
        XCTAssertEqual(dobashi?.books.count, 3)
        XCTAssertEqual(groups.first { $0.name == "倉田英之" }?.books.count, 1)
        XCTAssertEqual(groups.first { $0.name == "スタジオオルフェ" }?.books.count, 1)
    }

    @MainActor
    func testIPadAdaptiveLayoutAndSpreadComposition() {
        // iPhone (compact) always stays 3 columns (unchanged)
        XCTAssertEqual(ShioriLayout.columnCount(for: 393, isRegular: false), 3)
        XCTAssertEqual(ShioriLayout.columnCount(for: 852, isRegular: false), 3)

        // iPad adapts from 5 cols in Portrait (820pt) to 7 cols in Landscape (1180pt)
        XCTAssertEqual(ShioriLayout.columnCount(for: 820, isRegular: true), 5)
        XCTAssertEqual(ShioriLayout.columnCount(for: 1180, isRegular: true), 7)

        // Two-page spread composition produces a wide (>1.3:1) spread image
        let pageFormat = UIGraphicsImageRendererFormat()
        pageFormat.scale = 1.0
        let left = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1280), format: pageFormat).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 1280))
        }
        let right = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1280), format: pageFormat).image { ctx in
            UIColor.systemGray6.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 1280))
        }

        let composed = SpreadImageComposer.compose(left: left, right: right, darkBackground: true, expectedDoublePage: true)
        XCTAssertNotNil(composed)
        if let composed {
            XCTAssertGreaterThan(composed.size.width / composed.size.height, 1.3)
        }

        // Half-spread fallback preserves spread aspect ratio instead of collapsing to a centered single page
        let halfSpread = SpreadImageComposer.compose(left: left, right: nil, darkBackground: true, expectedDoublePage: true)
        XCTAssertNotNil(halfSpread)
        if let halfSpread {
            XCTAssertGreaterThan(halfSpread.size.width / halfSpread.size.height, 1.3)
        }
    }

    @MainActor
    func testLargeLibraryDiscoverCachingAndProgressUpdatePerformance() {
        let store = LibraryStore(jellyfinClient: JellyfinClient(), downloadManager: DownloadManager(), inMemoryStore: true)
        let now = Date()
        var syntheticBooks: [MangaItem] = []
        syntheticBooks.reserveCapacity(1500)
        let imprints = ["まんがタイムKRコミックス", "角川コミックス", "ジャンプコミックス", "電撃コミックス", "ヤングアニマルコミックス", "講談社コミックス", "サンデーコミックス", "芳文社コミックス"]
        for i in 0..<1500 {
            let seriesIdx = i / 3
            let vol = (i % 3) + 1
            let imprint = imprints[seriesIdx % imprints.count]
            syntheticBooks.append(MangaItem(
                id: "perf-\(i)",
                title: "テスト漫画シリーズ\(seriesIdx) \(vol)巻 (\(imprint))",
                author: "著者\(seriesIdx % 250)",
                source: .jellyfin,
                currentPage: i == 0 ? 5 : 0,
                totalPages: 180,
                isFavorite: i < 10,
                lastReadDate: i == 0 ? now : nil,
                dateAdded: now.addingTimeInterval(Double(-i * 3600))
            ))
        }
        store.books = syntheticBooks

        // Warm caches once
        _ = store.discoverAuthorGroups
        _ = store.discoverTitleGroups
        _ = store.recommendedSeries(limit: 12)
        _ = store.recentlyAddedSeries(limit: 12)
        _ = store.randomSeries(seed: 42, limit: 12)

        // Simulate 20 rapid page turns + Discover & Series/Author O(1) lookups (< 100ms total)
        let t0 = CFAbsoluteTimeGetCurrent()
        for page in 6..<26 {
            store.updateReadingProgress(bookId: "perf-0", currentPage: page, totalPages: 180, recordHistory: true)
            XCTAssertEqual(store.discoverAuthorGroups.count, 250)
            XCTAssertEqual(store.discoverTitleGroups.count, 500)
            XCTAssertEqual(store.recommendedSeries(limit: 12).count, 12)
            XCTAssertEqual(store.recentlyAddedSeries(limit: 12).count, 12)
            XCTAssertEqual(store.randomSeries(seed: 42, limit: 12).count, 12)
            XCTAssertEqual(store.seriesBooks(named: "テスト漫画シリーズ0").count, 3)
            XCTAssertEqual(store.authorBooks(named: "著者0").count, 6)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        XCTAssertLessThan(elapsedMs, 100.0, "20 page turns + Discover/Index lookups took \(elapsedMs)ms (expected < 100ms)")

        // P0-0 regression check: stale book copy from cached group resolves to live reading page
        let staleCopy = syntheticBooks[0]
        XCTAssertEqual(staleCopy.currentPage, 5)
        XCTAssertEqual(store.live(staleCopy).currentPage, 25)
        XCTAssertEqual(store.readingState(for: staleCopy.id).currentPage, 25)

        // Limit 60 prefix matches limit 12
        let rec12 = store.recommendedSeries(limit: 12).map(\.id)
        let rec60 = store.recommendedSeries(limit: 60).map(\.id)
        XCTAssertEqual(Array(rec60.prefix(12)), rec12)

        // Author sort on 1,500 books uses precomputed BookDerived keys (< 100ms)
        let tSort = CFAbsoluteTimeGetCurrent()
        let sorted = store.filteredBooks(shelfId: nil, filter: .all, searchText: "", sortOrder: .authorAscending)
        let sortMs = (CFAbsoluteTimeGetCurrent() - tSort) * 1000.0
        XCTAssertEqual(sorted.count, 1500)
        XCTAssertLessThan(sortMs, 100.0, "Author sort on 1,500 books took \(sortMs)ms (expected < 100ms)")
    }

    func testFastCoverHeaderWideDetectionAndNormalizedCropRect() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_perf_\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let spec = SampleEPUBGenerator.defaultSamples[0]
        try SampleEPUBGenerator.generateEPUB(spec: spec, at: tempURL)

        let cover = EPUBParser.extractCoverImageFast(from: tempURL, maxPixelDimension: 300)
        XCTAssertNotNil(cover)
        if let cover {
            let maxSide = max(cover.size.width * cover.scale, cover.size.height * cover.scale)
            XCTAssertLessThanOrEqual(maxSide, 320)
        }

        let document = try EPUBParser.open(url: tempURL)
        let widePages = await document.detectWidePageIndicesHeaderOnly()
        XCTAssertTrue(widePages.contains(spec.pageCount - 2))

        async let p1 = document.loadPageImage(at: 1, maxPixelDimension: 1200, isForeground: true)
        async let p2 = document.loadPageImage(at: 1, maxPixelDimension: 1200, isForeground: true)
        let (img1, img2) = await (p1, p2)
        XCTAssertNotNil(img1)
        XCTAssertNotNil(img2)

        if let img1 {
            let rect = ImageProcessor.detectNormalizedContentRect(in: img1, cacheKey: "test-page-1")
            XCTAssertGreaterThan(rect.width, 0)
            XCTAssertLessThanOrEqual(rect.width, 1.0)
            XCTAssertEqual(ImageProcessor.cachedNormalizedContentRect(forKey: "test-page-1"), rect)
        }

        document.clearImageCaches()
    }

    func testEPUBCompressorReducesSizeAndRemainsReadable() async throws {
        // 1. Display profile math: High preserves original resolution (0); Standard/Compact/Ultra fit 100% native display width
        let iPhonePro = DeviceDisplayProfile(shortEdgePx: 1206, longEdgePx: 2622, isPad: false)
        let iPad11 = DeviceDisplayProfile(shortEdgePx: 1640, longEdgePx: 2360, isPad: true)
        XCTAssertEqual(iPhonePro.portraitPageMaxPixel(for: .high), 0)
        XCTAssertEqual(iPad11.portraitPageMaxPixel(for: .high), 0)
        XCTAssertEqual(iPhonePro.portraitPageMaxPixel(for: .standard), 1749)
        XCTAssertEqual(iPhonePro.portraitPageMaxPixel(for: .compact), 1749)
        XCTAssertEqual(iPhonePro.portraitPageMaxPixel(for: .ultraCompact), 1749)
        XCTAssertEqual(iPad11.portraitPageMaxPixel(for: .standard), 2360)
        XCTAssertEqual(iPad11.portraitPageMaxPixel(for: .compact), 2360)
        XCTAssertLessThan(DownloadQuality.high.compressionRank, DownloadQuality.standard.compressionRank)
        XCTAssertLessThan(DownloadQuality.standard.compressionRank, DownloadQuality.compact.compressionRank)
        XCTAssertLessThan(DownloadQuality.compact.compressionRank, DownloadQuality.ultraCompact.compressionRank)
        XCTAssertGreaterThan(
            iPhonePro.targetMaxPixel(forImageWidth: 2714, height: 1920, quality: .standard),
            iPhonePro.targetMaxPixel(forImageWidth: 1357, height: 1920, quality: .standard)
        )

        // 2. Real EPUB compression & readability check
        let fm = FileManager.default
        let sourceURL = fm.temporaryDirectory.appendingPathComponent("test_compress_src_\(UUID().uuidString).epub")
        let compactURL = fm.temporaryDirectory.appendingPathComponent("test_compress_out_\(UUID().uuidString).epub")
        let ultraURL = fm.temporaryDirectory.appendingPathComponent("test_compress_ultra_\(UUID().uuidString).epub")
        let origURL = fm.temporaryDirectory.appendingPathComponent("test_compress_orig_\(UUID().uuidString).epub")
        defer {
            try? fm.removeItem(at: sourceURL)
            try? fm.removeItem(at: compactURL)
            try? fm.removeItem(at: ultraURL)
            try? fm.removeItem(at: origURL)
        }

        let spec = SampleEPUBGenerator.defaultSamples[0]
        try SampleEPUBGenerator.generateEPUB(spec: spec, at: sourceURL)

        let compactResult = try EPUBCompressor.compress(
            inputURL: sourceURL,
            outputURL: compactURL,
            quality: .compact,
            displayProfile: iPhonePro
        )
        XCTAssertGreaterThan(compactResult.processedImageCount, 0)
        XCTAssertGreaterThan(compactResult.compressedBytes, 0)
        XCTAssertLessThan(compactResult.compressedBytes, compactResult.originalBytes)

        let ultraResult = try EPUBCompressor.compress(
            inputURL: sourceURL,
            outputURL: ultraURL,
            quality: .ultraCompact,
            displayProfile: iPhonePro
        )
        XCTAssertLessThanOrEqual(ultraResult.compressedBytes, compactResult.compressedBytes)

        // Optimized EPUB must open cleanly and decode pages via ImageIO regardless of HEIC/JPEG container.
        let doc = try EPUBParser.open(url: compactURL)
        XCTAssertEqual(doc.pageCount, spec.pageCount)
        let firstPage = await doc.loadPageImage(at: 0, maxPixelDimension: 1200, isForeground: true)
        XCTAssertNotNil(firstPage)

        // `.original` passes through untouched.
        let origResult = try EPUBCompressor.compress(
            inputURL: sourceURL,
            outputURL: origURL,
            quality: .original,
            displayProfile: iPhonePro
        )
        XCTAssertEqual(origResult.compressedBytes, origResult.originalBytes)
        XCTAssertEqual(origResult.reencodedImageCount, 0)

        // Backward-compatible decoding of legacy ReaderSettings JSON without `downloadQuality`.
        let legacyJSON = Data("{\"readingDirection\":\"rtl\"}".utf8)
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.downloadQuality, .original)
    }

    @MainActor
    func testBatchOptimizationPersistsDBFlagAndSkipsAlreadyOptimizedBooks() async throws {
        let fm = FileManager.default
        let booksDir = fm.temporaryDirectory.appendingPathComponent("test_batch_opt_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: booksDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: booksDir) }

        let bookId = "book-opt-1"
        let fileName = "\(bookId).epub"
        let epubURL = booksDir.appendingPathComponent(fileName)
        try SampleEPUBGenerator.generateEPUB(spec: SampleEPUBGenerator.defaultSamples[0], at: epubURL)
        let originalSize = Int64((try epubURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        let dm = DownloadManager(booksDirectory: booksDir)
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(),
            downloadManager: dm,
            inMemoryStore: true
        )
        let item = MangaItem(
            id: bookId,
            title: "Test Optimization Book",
            source: .jellyfin,
            jellyfinItemId: "jf-1",
            localFileName: fileName,
            fileSizeBytes: originalSize
        )
        store.books = [item]
        dm.registerLocalFile(named: fileName, bookId: bookId, sizeBytes: originalSize)

        XCTAssertEqual(store.unoptimizedDownloadedBookCount, 1)
        XCTAssertEqual(store.optimizableBookCount(for: .high), 1)

        let iPhonePro = DeviceDisplayProfile(shortEdgePx: 1206, longEdgePx: 2622, isPad: false)
        let firstPass = await store.optimizeDownloadedBooks(quality: .high, displayProfile: iPhonePro)
        XCTAssertEqual(firstPass.optimizedCount, 1)
        XCTAssertEqual(firstPass.skippedCount, 0)
        XCTAssertGreaterThan(firstPass.savedBytes, 0)
        XCTAssertEqual(store.live(item).optimizedQuality, .high)
        XCTAssertEqual(store.unoptimizedDownloadedBookCount, 0)

        // Running `.high` again must skip because DB flag already marks `.high`.
        let secondPass = await store.optimizeDownloadedBooks(quality: .high, displayProfile: iPhonePro)
        XCTAssertEqual(secondPass.optimizedCount, 0)
        XCTAssertEqual(secondPass.skippedCount, 1)

        // Running a stronger tier (`.ultraCompact`) IS allowed and upgrades the DB flag.
        XCTAssertEqual(store.optimizableBookCount(for: .ultraCompact), 1)
        let thirdPass = await store.optimizeDownloadedBooks(quality: .ultraCompact, displayProfile: iPhonePro)
        XCTAssertEqual(thirdPass.optimizedCount, 1)
        XCTAssertEqual(store.live(item).optimizedQuality, .ultraCompact)

        // Deleting local download clears the DB optimization flag.
        store.deleteDownloadedFile(for: store.live(item))
        XCTAssertNil(store.live(item).optimizedQuality)
    }
}
