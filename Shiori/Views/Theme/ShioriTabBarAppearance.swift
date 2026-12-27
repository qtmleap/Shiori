import ShioriCore
import SwiftUI
import UIKit

/// The tab bar's look per shelf theme.
///
/// Set through UIKit only: SwiftUI's `.toolbarBackground(_:for: .tabBar)` installs its own `UITabBarAppearance`, which
/// puts the unreadable default gray back on inactive items.
@MainActor
enum ShioriTabBarAppearance {
    struct Configuration {
        let standard: UITabBarAppearance
        let scrollEdge: UITabBarAppearance
        let inactiveItemColor: UIColor
    }

    static func configuration(for appearance: ShelfAppearance) -> Configuration {
        let palette = ShioriPalette(appearance: appearance)
        let inactive = inactiveItemColor(for: appearance)
        let standard = UITabBarAppearance()
        let scrollEdge = UITabBarAppearance()
        if palette.isCustomWarmTheme {
            for bar in [standard, scrollEdge] {
                bar.configureWithOpaqueBackground()
                bar.backgroundColor = UIColor(palette.tabBarBackground)
            }
        } else {
            standard.configureWithDefaultBackground()
            scrollEdge.configureWithTransparentBackground()
        }
        for bar in [standard, scrollEdge] {
            let layouts = [bar.stackedLayoutAppearance, bar.inlineLayoutAppearance, bar.compactInlineLayoutAppearance]
            for layout in layouts {
                layout.normal.iconColor = inactive
                layout.normal.titleTextAttributes = [.foregroundColor: inactive]
                // Elsewhere the selected tab follows the tint.
                if appearance == .maple {
                    let selected = UIColor(palette.tabSelectionTint)
                    layout.selected.iconColor = selected
                    layout.selected.titleTextAttributes = [.foregroundColor: selected]
                }
            }
        }
        return Configuration(standard: standard, scrollEdge: scrollEdge, inactiveItemColor: inactive)
    }

    /// Styles future tab bars and those already on screen, which ignore later changes of the appearance proxy.
    static func apply(_ appearance: ShelfAppearance) {
        let configuration = configuration(for: appearance)
        style(UITabBar.appearance(), with: configuration)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let root = window.rootViewController else { continue }
                for controller in tabBarControllers(in: root) {
                    style(controller.tabBar, with: configuration)
                }
            }
        }
    }

    private static func style(_ tabBar: UITabBar, with configuration: Configuration) {
        tabBar.standardAppearance = configuration.standard
        tabBar.scrollEdgeAppearance = configuration.scrollEdge
        tabBar.unselectedItemTintColor = configuration.inactiveItemColor
    }

    private static func tabBarControllers(in controller: UIViewController) -> [UITabBarController] {
        if let tabBarController = controller as? UITabBarController {
            return [tabBarController]
        }
        return controller.children.flatMap(tabBarControllers(in:))
    }

    private static func inactiveItemColor(for appearance: ShelfAppearance) -> UIColor {
        switch appearance {
            case .walnut:
                UIColor(ShioriPalette(appearance: appearance).secondaryText)
            case .maple:
                // Slightly darker than the secondary ink, for 7:1 on the tab bar.
                UIColor(red: 0.30, green: 0.22, blue: 0.15, alpha: 1)
            case .system:
                // UIKit may resolve this off the main thread.
                UIColor { @Sendable trait in
                    trait.userInterfaceStyle == .dark
                        ? UIColor(white: 0.68, alpha: 1)
                        : UIColor(white: 0.32, alpha: 1)
                }
        }
    }
}
