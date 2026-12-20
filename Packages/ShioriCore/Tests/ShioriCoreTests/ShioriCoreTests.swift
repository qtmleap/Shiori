@testable import ShioriCore
import XCTest

final class ShioriCoreTests: XCTestCase {
    func testSampleEPUBGenerationAndSwiftSoupZIPFoundationParsing() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_core_sample_\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let spec = SampleEPUBGenerator.defaultSamples[0]
        try SampleEPUBGenerator.generateEPUB(spec: spec, at: tempURL)

        let document = try EPUBParser.open(url: tempURL)
        XCTAssertEqual(document.metadata.title, spec.title)
        XCTAssertEqual(document.metadata.author, spec.author)
        XCTAssertEqual(document.metadata.pageProgressionDirection, .rtl)
        XCTAssertTrue(document.metadata.isFixedLayout)
        XCTAssertEqual(document.pageCount, spec.pageCount)
        XCTAssertGreaterThanOrEqual(document.toc.count, 3)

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
            spreadShift: false,
        )
        XCTAssertEqual(standard.map(\.pageIndices), [[0], [1, 2], [3, 4], [5]])

        let rtlPair = standard[1].visualPair(direction: .rtl)
        XCTAssertEqual(rtlPair.right, 1)
        XCTAssertEqual(rtlPair.left, 2)

        let shifted = SpreadLayoutEngine.buildSlots(
            pageCount: 6,
            isDoublePage: true,
            singleCoverPage: true,
            spreadShift: true,
        )
        XCTAssertEqual(shifted.map(\.pageIndices), [[0, 1], [2, 3], [4, 5]])

        let withWide = SpreadLayoutEngine.buildSlots(
            pageCount: 6,
            isDoublePage: true,
            singleCoverPage: true,
            spreadShift: false,
            widePageIndices: [3],
        )
        XCTAssertEqual(withWide.map(\.pageIndices), [[0], [1, 2], [3], [4, 5]])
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
}
