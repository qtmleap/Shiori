@testable import Shiori
import XCTest

@MainActor
private final class MockAppIconApplier: AppIconApplying {
    var supportsAlternateIcons = true
    var alternateIconName: String?
    var error: (any Error)?
    var onFirstChange: (@MainActor () async -> Void)?
    private(set) var calls: [String?] = []

    func setAlternateIconName(_ name: String?) async throws {
        calls.append(name)
        if calls.count == 1 {
            await onFirstChange?()
        }
        if let error {
            throw error
        }
        alternateIconName = name
    }
}

private struct MockIconError: LocalizedError {
    var errorDescription: String? {
        "boom"
    }
}

@MainActor extension ShioriTests {
    func testAppIconOptionNamingAndDefault() {
        XCTAssertEqual(AppIconOption.allCases.count, 16)
        XCTAssertEqual(AppIconOption.defaultOption.rawValue, 2)
        XCTAssertNil(AppIconOption.ribbonS.alternateIconName)
        XCTAssertEqual(AppIconOption.ribbonS.previewAssetName, "IconPreview02")
        XCTAssertEqual(AppIconOption.bookmarkedBook.alternateIconName, "AppIcon01")
        XCTAssertEqual(AppIconOption.mangaPanel.alternateIconName, "AppIcon03")
        XCTAssertEqual(AppIconOption.openPages.alternateIconName, "AppIcon16")
        XCTAssertEqual(AppIconOption.openPages.previewAssetName, "IconPreview16")
        XCTAssertEqual(Set(AppIconOption.allCases.map(\.previewAssetName)).count, 16)
        XCTAssertEqual(AppIconOption.allCases.compactMap(\.alternateIconName).count, 15)
        XCTAssertEqual(AppIconOption(alternateIconName: nil), .ribbonS)
        XCTAssertEqual(AppIconOption(alternateIconName: "AppIcon07"), .bookshelf)
        XCTAssertEqual(AppIconOption(alternateIconName: "AppIconRemoved"), .ribbonS)
        for option in AppIconOption.allCases {
            XCTAssertEqual(AppIconOption(alternateIconName: option.alternateIconName), option)
        }
    }

    func testAppIconControllerSelectsAndMirrorsNativeState() async {
        let applier = MockAppIconApplier()
        applier.alternateIconName = "AppIcon05"
        let controller = AppIconController(applier: applier)
        XCTAssertEqual(controller.current, .moonlitReading)

        await controller.select(.ribbonS)
        XCTAssertEqual(applier.calls.count, 1)
        XCTAssertNil(applier.calls[0])
        XCTAssertEqual(controller.current, .ribbonS)
        XCTAssertNil(controller.pending)

        await controller.select(.fox)
        XCTAssertEqual(applier.calls, [nil, "AppIcon04"])
        XCTAssertEqual(controller.current, .fox)

        // Native state changed externally (e.g. while backgrounded); refresh picks it up.
        applier.alternateIconName = nil
        controller.refresh()
        XCTAssertEqual(controller.current, .ribbonS)
    }

    func testAppIconControllerNoOpAndUnsupported() async {
        let applier = MockAppIconApplier()
        let controller = AppIconController(applier: applier)
        await controller.select(.ribbonS)
        XCTAssertTrue(applier.calls.isEmpty)
        XCTAssertNil(controller.failure)

        applier.supportsAlternateIcons = false
        await controller.select(.cat)
        XCTAssertTrue(applier.calls.isEmpty)
        XCTAssertEqual(controller.failure, .unsupported)
        XCTAssertEqual(controller.current, .ribbonS)
    }

    func testAppIconControllerFailureKeepsNativeState() async {
        let applier = MockAppIconApplier()
        applier.error = MockIconError()
        let controller = AppIconController(applier: applier)
        await controller.select(.crane)
        XCTAssertEqual(controller.failure, .system("boom"))
        XCTAssertEqual(controller.current, .ribbonS)
        XCTAssertNil(controller.pending)
    }

    func testAppIconControllerIgnoresRapidTapsWhileChanging() async {
        let applier = MockAppIconApplier()
        let controller = AppIconController(applier: applier)
        applier.onFirstChange = {
            XCTAssertEqual(controller.pending, .sakura)
            XCTAssertTrue(controller.isChanging)
            await controller.select(.fuji)
        }
        defer { applier.onFirstChange = nil }
        await controller.select(.sakura)
        XCTAssertEqual(applier.calls.count, 1)
        XCTAssertEqual(applier.calls, ["AppIcon15"])
        XCTAssertEqual(controller.current, .sakura)
    }
}
