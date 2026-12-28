@testable import Shiori
import ShioriCore
import SwiftUI
import UIKit
import XCTest

/// WCAG 2 contrast ratio of two opaque colors.
func wcagContrast(
    _ first: UIColor, _ second: UIColor, file: StaticString = #filePath, line: UInt = #line,
) -> Double {
    func luminance(_ color: UIColor) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha), file: file, line: line)
        XCTAssertEqual(
            alpha, 1, accuracy: 0.001, "Contrast of a translucent ink depends on what is behind it", file: file, line: line,
        )
        let linear = [red, green, blue].map { value -> Double in
            let channel = Double(value)
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
    let pair = [luminance(first), luminance(second)].sorted()
    return (pair[1] + 0.05) / (pair[0] + 0.05)
}

@MainActor
extension ShioriTests {
    private func normalStates(of appearance: UITabBarAppearance) -> [UITabBarItemStateAppearance] {
        [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance]
            .map(\.normal)
    }

    func testInactiveTabItemsAreReadableOnTheWarmTabBars() throws {
        for shelf in [ShelfAppearance.maple, .walnut] {
            let configuration = ShioriTabBarAppearance.configuration(for: shelf)
            for bar in [configuration.standard, configuration.scrollEdge] {
                let background = try XCTUnwrap(bar.backgroundColor, "\(shelf)")
                XCTAssertGreaterThanOrEqual(wcagContrast(configuration.inactiveItemColor, background), 8, "\(shelf)")
                for state in normalStates(of: bar) {
                    let icon = try XCTUnwrap(state.iconColor)
                    let title = try XCTUnwrap(state.titleTextAttributes[.foregroundColor] as? UIColor)
                    XCTAssertGreaterThanOrEqual(wcagContrast(icon, background), 8, "\(shelf) icon")
                    XCTAssertGreaterThanOrEqual(wcagContrast(title, background), 8, "\(shelf) title")
                }
            }
        }
    }

    func testInactiveTabItemsOfTheSystemThemeFollowTheColorScheme() {
        let color = ShioriTabBarAppearance.configuration(for: .system).inactiveItemColor
        for (style, background) in [(UIUserInterfaceStyle.light, UIColor.white), (.dark, .black)] {
            let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            XCTAssertGreaterThanOrEqual(wcagContrast(resolved, background), 4.5)
        }
    }

    /// The proxy only reaches future tab bars, and SwiftUI may install an appearance of its own.
    func testTheTabBarOnScreenFollowsTheShelfTheme() async throws {
        let fixture = try LockHostFixture(lockEnabled: false)
        addTeardownBlock { @MainActor in
            await fixture.tearDown()
            ShioriTabBarAppearance.apply(.system)
        }
        fixture.library.settingsStore.shelfAppearance = .walnut
        fixture.host(RootView())
        func tabBar(in controller: UIViewController?) -> UITabBar? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController {
                return tabs.tabBar
            }
            return controller.children.lazy.compactMap { tabBar(in: $0) }.first
        }
        try await waitUntil("tab bar") { tabBar(in: fixture.window.rootViewController) != nil }

        for shelf in [ShelfAppearance.maple, .walnut] {
            fixture.library.settingsStore.shelfAppearance = shelf
            let expected = ShioriTabBarAppearance.configuration(for: shelf)
            try await waitUntil("\(shelf) tab bar") {
                guard let bar = tabBar(in: fixture.window.rootViewController) else { return false }
                return [bar.standardAppearance, bar.scrollEdgeAppearance].allSatisfy { appearance in
                    guard let appearance else { return false }
                    return appearance.backgroundColor?.cgColor == expected.standard.backgroundColor?.cgColor
                        && normalStates(of: appearance).allSatisfy { $0.iconColor?.cgColor == expected.inactiveItemColor.cgColor }
                }
            }
        }
    }
}
