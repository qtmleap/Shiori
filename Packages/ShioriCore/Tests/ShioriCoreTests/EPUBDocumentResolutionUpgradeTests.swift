@testable import ShioriCore
import UIKit
import XCTest

/// R-001: a page cached at a low resolution is a placeholder, not the answer to a larger request.
final class EPUBDocumentResolutionUpgradeTests: XCTestCase {
    private var previousPixelLimit: CGFloat = 0

    override func setUp() {
        super.setUp()
        previousPixelLimit = EPUBDocument.defaultPageMaxPixelDimension
        EPUBDocument.defaultPageMaxPixelDimension = 1200
    }

    override func tearDown() {
        EPUBDocument.defaultPageMaxPixelDimension = previousPixelLimit
        super.tearDown()
    }

    /// A one-page CBZ whose image has exactly `width` x `height` pixels.
    private func document(width: Int, height: Int) throws -> EPUBDocument {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return try openArchive([("001.png", data)])
    }

    func testLowResCachedPageUpgradesToFullTargetResolution() async throws {
        let document = try document(width: 1200, height: 3600)
        XCTAssertNil(document.cachedPageImageStatus(at: 0, targetMaxPixelDimension: 3600))

        let first = await document.loadPageImage(at: 0, maxPixelDimension: 1200)
        let low = try XCTUnwrap(first)
        XCTAssertEqual(EPUBDocument.pixelLongestSide(of: low), 1200)

        let placeholder = try XCTUnwrap(document.cachedPageImageStatus(at: 0, targetMaxPixelDimension: 3600))
        XCTAssertTrue(placeholder.image === low)
        XCTAssertFalse(placeholder.satisfiesTarget)

        let second = await document.loadPageImage(at: 0, maxPixelDimension: 3600)
        let upgraded = try XCTUnwrap(second)
        XCTAssertGreaterThanOrEqual(EPUBDocument.pixelLongestSide(of: upgraded), 3500)

        let status = try XCTUnwrap(document.cachedPageImageStatus(at: 0, targetMaxPixelDimension: 3600))
        XCTAssertTrue(status.image === upgraded)
        XCTAssertTrue(status.satisfiesTarget)

        // The sharper bitmap also serves a later page-sized request.
        let reused = await document.loadPageImage(at: 0, maxPixelDimension: 1200)
        XCTAssertTrue(reused === upgraded)
    }

    func testSmallSourceImageSatisfiesHigherTargetWithoutRedundantUpgrade() async throws {
        let document = try document(width: 600, height: 900)
        let first = await document.loadPageImage(at: 0, maxPixelDimension: 1200)
        let loaded = try XCTUnwrap(first)
        XCTAssertEqual(EPUBDocument.pixelLongestSide(of: loaded), 900)

        let status = try XCTUnwrap(document.cachedPageImageStatus(at: 0, targetMaxPixelDimension: 3600))
        XCTAssertTrue(status.satisfiesTarget)

        XCTAssertTrue(status.image === loaded, "the placeholder already is the whole source")
    }
}
