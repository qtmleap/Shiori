@testable import Shiori
import ShioriCore
import XCTest

extension ShioriTests {
    func testTextPagesAreNeverPairedInDoubleSpreads() {
        // Pages: 0 image, 1 text, 2 image, 3 image, 4 text, 5 text, 6 image
        let text: Set = [1, 4, 5]
        for singleCover in [false, true] {
            for shift in [false, true] {
                let slots = SpreadLayoutEngine.buildSlots(
                    pageCount: 7,
                    isDoublePage: true,
                    singleCoverPage: singleCover,
                    spreadShift: shift,
                    textPageIndices: text,
                )
                for slot in slots where slot.pageIndices.contains(where: text.contains) {
                    XCTAssertEqual(slot.pageIndices.count, 1, "text page paired: \(slot.pageIndices)")
                }
                XCTAssertEqual(slots.flatMap(\.pageIndices), Array(0 ..< 7), "every page appears exactly once")
            }
        }
    }

    func testTextPageBetweenImagesKeepsNeighbourPairing() {
        let slots = SpreadLayoutEngine.buildSlots(
            pageCount: 6,
            isDoublePage: true,
            singleCoverPage: false,
            spreadShift: false,
            textPageIndices: [2],
        )
        XCTAssertEqual(slots.map(\.pageIndices), [[0, 1], [2], [3, 4], [5]])
    }

    func testTextAndWidePagesBothStaySolo() {
        let slots = SpreadLayoutEngine.buildSlots(
            pageCount: 5,
            isDoublePage: true,
            singleCoverPage: false,
            spreadShift: false,
            widePageIndices: [3],
            textPageIndices: [1],
        )
        XCTAssertEqual(slots.map(\.pageIndices), [[0], [1], [2], [3], [4]])
    }

    func testSinglePageModeAndEmptyTextSetAreUnchanged() {
        let single = SpreadLayoutEngine.buildSlots(
            pageCount: 4,
            isDoublePage: false,
            singleCoverPage: false,
            spreadShift: false,
            textPageIndices: [1],
        )
        XCTAssertEqual(single.map(\.pageIndices), [[0], [1], [2], [3]])

        let baseline = SpreadLayoutEngine.buildSlots(
            pageCount: 5,
            isDoublePage: true,
            singleCoverPage: true,
            spreadShift: false,
        )
        let withEmpty = SpreadLayoutEngine.buildSlots(
            pageCount: 5,
            isDoublePage: true,
            singleCoverPage: true,
            spreadShift: false,
            textPageIndices: [],
        )
        XCTAssertEqual(baseline, withEmpty)
    }
}
