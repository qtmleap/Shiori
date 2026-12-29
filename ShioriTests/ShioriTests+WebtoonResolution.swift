@testable import Shiori
import XCTest

@MainActor
extension ShioriTests {
    // MARK: - Webtoon resolution

    func testWebtoonTargetMaxPixelDimensionForTallStripAndLandscape() {
        func target(width: CGFloat, fallback: CGFloat, aspect: CGFloat?) -> CGFloat {
            WebtoonResolutionPolicy.targetMaxPixelDimension(
                viewportPixelWidth: width,
                defaultMaxPixel: fallback,
                aspectRatio: aspect,
            )
        }
        // A tall strip is bounded by its height: enough pixels to keep the width native, up to the limit.
        XCTAssertEqual(target(width: 1200, fallback: 1200, aspect: 0.5), 2400)
        XCTAssertEqual(target(width: 1200, fallback: 1200, aspect: 0.1), 4096)
        // Unknown, square and wide pages are bounded by the width.
        for aspect: CGFloat? in [nil, 1, 1.5, 0] {
            XCTAssertEqual(target(width: 1179, fallback: 1200, aspect: aspect), 1200)
        }
        // A landscape iPad is wider than the portrait default.
        XCTAssertEqual(target(width: 2732, fallback: 2048, aspect: 1.5), 2732)
        XCTAssertEqual(target(width: 2732, fallback: 2048, aspect: 0.5), 4096)
        XCTAssertEqual(target(width: 5000, fallback: 2048, aspect: nil), 4096)
    }
}
