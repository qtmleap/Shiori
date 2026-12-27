@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// Events that reach the reader late or in an unusual order on a busy device.
@MainActor
final class ReaderRaceTests: XCTestCase {
    /// SwiftUI can deliver an update prepared before the latest page turn; it still carries the previous slot.
    func testLateUpdateDoesNotTurnBack() async throws {
        let reader = try await PagedReaderHarness()
        reader.coordinator.step(by: 1)
        XCTAssertEqual(reader.slotIndex, 1)

        reader.coordinator.slotIndexDelivered(0)
        XCTAssertEqual(reader.page.slotIndex, 1)
        await reader.nextMainQueueTurn()
        XCTAssertEqual(reader.page.slotIndex, 1)
        XCTAssertEqual(reader.visiblePage?.slotIndex, 1)
        XCTAssertEqual(reader.slotIndex, 1)
    }

    func testJumpFromOutsideIsFollowedBeforeAndAfterTheTurnIsConfirmed() async throws {
        let reader = try await PagedReaderHarness()
        reader.coordinator.step(by: 1)
        // The slider moves on before SwiftUI has confirmed the page turn.
        reader.slotIndex = 2
        reader.coordinator.slotIndexDelivered(2)
        await reader.nextMainQueueTurn()
        XCTAssertEqual(reader.visiblePage?.slotIndex, 2)

        reader.coordinator.slotIndexDelivered(2)
        reader.slotIndex = 0
        reader.coordinator.slotIndexDelivered(0)
        XCTAssertEqual(reader.visiblePage?.slotIndex, 0, "Nothing is outstanding, so the jump is immediate")
    }

    /// WebKit reports 980 x 2121 for a page it has not laid out yet, also after loading has finished.
    func testEmptyWebPageDoesNotCountAsLaidOut() {
        let phone = CGSize(width: 390, height: 844)
        func isLaidOut(_ content: CGSize, vertical: Bool, viewport: CGSize? = nil) -> Bool {
            TextScrollGeometry(vertical: vertical, contentSize: content, viewportSize: viewport ?? phone).isLaidOut
        }
        for vertical in [true, false] {
            XCTAssertFalse(isLaidOut(CGSize(width: 980, height: 2121), vertical: vertical))
            XCTAssertFalse(isLaidOut(.zero, vertical: vertical))
            XCTAssertFalse(isLaidOut(phone, vertical: vertical, viewport: .zero))
            XCTAssertTrue(isLaidOut(phone, vertical: vertical), "A short chapter")
        }
        // On a screen wider than 980 points the empty page is smaller than the viewport.
        let pad = CGSize(width: 1366, height: 1024)
        for vertical in [true, false] {
            XCTAssertFalse(isLaidOut(CGSize(width: 980, height: 735), vertical: vertical, viewport: pad))
            XCTAssertTrue(isLaidOut(pad, vertical: vertical, viewport: pad))
        }
        XCTAssertTrue(isLaidOut(CGSize(width: 10697, height: 844), vertical: true))
        XCTAssertTrue(isLaidOut(CGSize(width: 390, height: 9000), vertical: false))
    }
}
