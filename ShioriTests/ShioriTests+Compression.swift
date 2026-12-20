@testable import Shiori
import ShioriCore
import XCTest

extension ShioriTests {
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
            iPhonePro.targetMaxPixel(forImageWidth: 1357, height: 1920, quality: .standard),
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
            displayProfile: iPhonePro,
        )
        XCTAssertGreaterThan(compactResult.processedImageCount, 0)
        XCTAssertGreaterThan(compactResult.compressedBytes, 0)
        XCTAssertLessThan(compactResult.compressedBytes, compactResult.originalBytes)

        let ultraResult = try EPUBCompressor.compress(
            inputURL: sourceURL,
            outputURL: ultraURL,
            quality: .ultraCompact,
            displayProfile: iPhonePro,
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
            displayProfile: iPhonePro,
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
        let originalSize = try Int64((epubURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        let dm = DownloadManager(booksDirectory: booksDir)
        let store = LibraryStore(
            jellyfinClient: JellyfinClient(),
            downloadManager: dm,
            inMemoryStore: true,
        )
        let item = MangaItem(
            id: bookId,
            title: "Test Optimization Book",
            source: .jellyfin,
            jellyfinItemId: "jf-1",
            localFileName: fileName,
            fileSizeBytes: originalSize,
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
