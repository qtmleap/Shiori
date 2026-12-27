import JellyfinSDK
@testable import Shiori
import ShioriCore
import XCTest

@MainActor
extension ShioriTests {
    // MARK: - Grouping

    func testCategoriesLeaveSeriesStackingAlone() {
        for grouping in [ShelfGrouping.author, .genre, .year] {
            for stacks in [true, false] {
                XCTAssertEqual(ShelfGroupingRule.stacksSeries(afterSelecting: grouping, current: stacks), stacks)
                XCTAssertEqual(ShelfGroupingRule.effective(stored: grouping, stacksSeries: stacks), grouping)
            }
        }
    }

    func testSeriesAndNoneAreTheTwoPositionsOfTheStackingSetting() {
        for stacks in [true, false] {
            XCTAssertTrue(ShelfGroupingRule.stacksSeries(afterSelecting: .series, current: stacks))
            XCTAssertFalse(ShelfGroupingRule.stacksSeries(afterSelecting: .none, current: stacks))
        }
        // Whatever was remembered, the menu never contradicts what the shelf does after a relaunch.
        for stored in [ShelfGrouping.series, .none] {
            XCTAssertEqual(ShelfGroupingRule.effective(stored: stored, stacksSeries: true), .series)
            XCTAssertEqual(ShelfGroupingRule.effective(stored: stored, stacksSeries: false), ShelfGrouping.none)
        }
    }

    // MARK: - Downloads

    func testDownloadsAreOnlyOfferedWithAValidLogin() throws {
        let client = ShioriCore.JellyfinClient(restorePersistedSession: false)
        XCTAssertFalse(client.canDownloadBooks)
        try client.saveSession(
            JellyfinServerSession(
                serverURL: "http://jf.local:8096", serverName: "Test", serverId: "server", userId: "user",
                username: "reader", deviceId: "d",
            ),
            token: "token",
        )
        XCTAssertTrue(client.canDownloadBooks)
        client.markAuthenticationExpired()
        XCTAssertFalse(client.canDownloadBooks)
    }

    // MARK: - App Transport Security

    func testConnectionsBlockedByAppTransportSecurityAreExplained() {
        let blocked = URLError(.appTransportSecurityRequiresSecureConnection)
        XCTAssertTrue(ConnectionSecurityFeedback.isBlocked(blocked))
        XCTAssertTrue(ConnectionSecurityFeedback.isBlocked(
            NSError(domain: "wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: blocked]),
        ))
        XCTAssertFalse(ConnectionSecurityFeedback.isBlocked(URLError(.cannotConnectToHost)))
        XCTAssertFalse(ConnectionSecurityFeedback.isBlocked(CancellationError()))

        for reason in [
            blocked.localizedDescription,
            "The resource could not be loaded because the App Transport Security policy requires the use of a secure connection.",
            "App Transport Security ポリシーにより、リソースを読み込めませんでした。",
            "操作を完了できませんでした。（NSURLErrorDomainエラー-1022）",
        ] {
            XCTAssertEqual(SyncFeedback.errorMessage(for: .failed(reason)), ConnectionSecurityFeedback.message, reason)
        }
        XCTAssertNotEqual(SyncFeedback.errorMessage(for: .failed("offline")), ConnectionSecurityFeedback.message)
    }

    func testPlainHTTPServersAreAllowedEverywhere() throws {
        let ats = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any])
        XCTAssertEqual(ats["NSAllowsArbitraryLoads"] as? Bool, true)
        // iOS ignores `NSAllowsArbitraryLoads` as soon as one of these is present.
        for key in ["NSAllowsLocalNetworking", "NSAllowsArbitraryLoadsInWebContent", "NSAllowsArbitraryLoadsForMedia"] {
            XCTAssertNil(ats[key], key)
        }
    }
}
