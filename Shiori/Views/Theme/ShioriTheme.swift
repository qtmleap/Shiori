import ShioriCore
import SwiftUI

/// Unified visual design tokens applied across every tab, list, and sheet in Shiori.
struct ShioriPalette {
    let appearance: ShelfAppearance

    var preferredColorScheme: ColorScheme? {
        switch appearance {
        case .walnut: return .dark
        case .maple: return .light
        case .system: return nil
        }
    }

    var isCustomWarmTheme: Bool {
        appearance == .walnut || appearance == .maple
    }

    var isDarkWood: Bool {
        appearance == .walnut
    }

    var backgroundTop: Color {
        switch appearance {
        case .walnut: return Color(red: 0.14, green: 0.10, blue: 0.07)
        case .maple: return Color(red: 0.95, green: 0.91, blue: 0.84)
        case .system: return Color(uiColor: .systemGroupedBackground)
        }
    }

    var backgroundBottom: Color {
        switch appearance {
        case .walnut: return Color(red: 0.09, green: 0.06, blue: 0.04)
        case .maple: return Color(red: 0.90, green: 0.84, blue: 0.75)
        case .system: return Color(uiColor: .systemGroupedBackground)
        }
    }

    var surface: Color {
        switch appearance {
        case .walnut: return Color(red: 0.21, green: 0.16, blue: 0.12)
        case .maple: return Color(red: 0.98, green: 0.96, blue: 0.92)
        case .system: return Color(uiColor: .secondarySystemGroupedBackground)
        }
    }

    var tabBarBackground: Color {
        switch appearance {
        case .walnut: return Color(red: 0.11, green: 0.08, blue: 0.05)
        case .maple: return Color(red: 0.92, green: 0.86, blue: 0.77)
        case .system: return Color(uiColor: .systemBackground)
        }
    }

    var primaryText: Color {
        switch appearance {
        case .walnut: return Color(red: 0.96, green: 0.93, blue: 0.88)
        case .maple: return Color(red: 0.22, green: 0.15, blue: 0.09)
        case .system: return .primary
        }
    }

    var backgroundGradient: LinearGradient {
        LinearGradient(
            colors: [backgroundTop, backgroundBottom],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

struct ShioriScreenBackgroundModifier: ViewModifier {
    let appearance: ShelfAppearance

    private var palette: ShioriPalette { ShioriPalette(appearance: appearance) }

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette.isCustomWarmTheme ? .hidden : .automatic)
            .background {
                palette.backgroundGradient.ignoresSafeArea()
            }
            .toolbarBackground(palette.tabBarBackground, for: .tabBar)
            .toolbarBackground(palette.isCustomWarmTheme ? .visible : .automatic, for: .tabBar)
            .tint(.accentColor)
    }
}

struct ShioriSheetBackgroundModifier: ViewModifier {
    let appearance: ShelfAppearance

    private var palette: ShioriPalette { ShioriPalette(appearance: appearance) }

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette.isCustomWarmTheme ? .hidden : .automatic)
            .background {
                palette.backgroundGradient.ignoresSafeArea()
            }
            .presentationBackground(palette.isCustomWarmTheme ? AnyShapeStyle(palette.backgroundTop) : AnyShapeStyle(.regularMaterial))
            .preferredColorScheme(palette.preferredColorScheme)
            .tint(.accentColor)
    }
}

extension View {
    func shioriScreenStyle(_ appearance: ShelfAppearance) -> some View {
        modifier(ShioriScreenBackgroundModifier(appearance: appearance))
    }

    func shioriSheetStyle(_ appearance: ShelfAppearance) -> some View {
        modifier(ShioriSheetBackgroundModifier(appearance: appearance))
    }

    func shioriCardRow(_ appearance: ShelfAppearance) -> some View {
        let palette = ShioriPalette(appearance: appearance)
        return self.listRowBackground(palette.isCustomWarmTheme ? palette.surface : nil)
    }
}
