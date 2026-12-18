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

    /// Higher-contrast secondary ink tuned for warm parchment/walnut backgrounds (WCAG AA on Maple).
    var secondaryText: Color {
        switch appearance {
        case .walnut: return Color(red: 0.74, green: 0.68, blue: 0.60)
        case .maple: return Color(red: 0.38, green: 0.30, blue: 0.22)
        case .system: return .secondary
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

    /// Applies a centered readable horizontal content margin for Form/List on iPad (regular width) only.
    /// Completely untouched (no-op) on iPhone (compact width).
    func shioriReadableScrollWidth(maxWidth: CGFloat = ShioriLayout.readableMaxWidth) -> some View {
        modifier(ShioriReadableScrollWidthModifier(maxWidth: maxWidth))
    }
}

/// Shared responsive layout tokens for iPad portrait & landscape while leaving iPhone layout 100% untouched.
enum ShioriLayout {
    static let readableMaxWidth: CGFloat = 700
    static let onboardingMaxWidth: CGFloat = 500
    static let iPadTargetCoverWidth: CGFloat = 144
    static let gridSpacing: CGFloat = 14
    static let horizontalPadding: CGFloat = 16

    /// Adaptive grid/shelf column count on iPad (~5 cols in Portrait, ~7 cols in Landscape),
    /// always fixed at 3 on iPhone (compact) so iPhone layout never changes.
    static func columnCount(for availableWidth: CGFloat, isRegular: Bool) -> Int {
        guard isRegular else { return 3 }
        let width = availableWidth > 100 ? availableWidth : 820
        let usable = max(width - horizontalPadding * 2, iPadTargetCoverWidth)
        let raw = Int(floor((usable + gridSpacing) / (iPadTargetCoverWidth + gridSpacing)))
        return max(4, min(raw, 8))
    }

    /// Horizontal shelf carousel cover width: 136pt on iPad, unchanged 104pt on iPhone.
    static func carouselCoverWidth(isRegular: Bool, compactWidth: CGFloat = 104) -> CGFloat {
        isRegular ? 136 : compactWidth
    }
}

/// Toolbar SF Symbol names adapted to avoid double-circle glyphs inside iOS 26 Liquid Glass circular buttons,
/// while keeping the classic `.circle` icons on iOS 17–25.
enum ShioriToolbarIcons {
    static var add: String {
        if #available(iOS 26.0, *) { return "plus" }
        return "plus.circle"
    }

    static var more: String {
        if #available(iOS 26.0, *) { return "ellipsis" }
        return "ellipsis.circle"
    }

    static var sort: String {
        if #available(iOS 26.0, *) { return "arrow.up.arrow.down" }
        return "arrow.up.arrow.down.circle"
    }

    static func filter(active: Bool) -> String {
        if #available(iOS 26.0, *) {
            return active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
        }
        return active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
    }
}

private struct ShioriReadableScrollWidthModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let maxWidth: CGFloat
    @State private var containerWidth: CGFloat = 0

    func body(content: Content) -> some View {
        if sizeClass == .regular {
            let margin = containerWidth > maxWidth + 32 ? (containerWidth - maxWidth) / 2 : 16
            content
                .contentMargins(.horizontal, margin, for: .scrollContent)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    if abs(newWidth - containerWidth) > 1 {
                        containerWidth = newWidth
                    }
                }
        } else {
            content
        }
    }
}

// MARK: - Apple Books-style Cover Zoom Transition & Floating Glass Capsules

/// Holds the most recently tapped cover's transition source ID without triggering SwiftUI invalidation.
@MainActor
final class ReaderTransitionSourceBox {
    var pendingSourceID: String?

    func markSource(_ id: String) {
        pendingSourceID = id
    }

    func consumeSourceID() -> String? {
        defer { pendingSourceID = nil }
        return pendingSourceID
    }
}

/// Non-observable environment value threading the reader zoom namespace and pending source ID to cover tiles.
struct ReaderTransitionContext {
    let namespace: Namespace.ID
    let box: ReaderTransitionSourceBox

    @MainActor
    func markSource(_ id: String) {
        box.markSource(id)
    }
}

private struct ReaderTransitionContextKey: EnvironmentKey {
    static let defaultValue: ReaderTransitionContext? = nil
}

extension EnvironmentValues {
    var readerTransition: ReaderTransitionContext? {
        get { self[ReaderTransitionContextKey.self] }
        set { self[ReaderTransitionContextKey.self] = newValue }
    }
}

extension View {
    /// Marks a book cover as a matched zoom transition source on iOS 18+ (Apple Books-style float-up open).
    @ViewBuilder
    func shioriReaderZoomSource(id: String, cornerRadius: CGFloat = 6) -> some View {
        modifier(ShioriReaderZoomSourceModifier(id: id, cornerRadius: cornerRadius))
    }

    /// Presents the reader with a matched zoom transition from the tapped book cover on iOS 18+.
    /// Built-in zoom interactive dismiss gestures (including left-edge swipe back) are disabled so
    /// RTL manga page-turns from the left edge never conflict; downward-only dismiss is handled by `PageCurlContainer`.
    @ViewBuilder
    func shioriReaderZoomDestination(sourceID: String, namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self
                .navigationTransition(.zoom(sourceID: sourceID, in: namespace))
                .interactiveDismissDisabled(true)
        } else {
            self
        }
    }

    /// Floating capsule glass surface matching iOS 26 Liquid Glass (with translucent fallback on iOS 17–25).
    /// Applies a tinted glass backing on iOS 26+ so white icons stay high-contrast over full-bleed white manga pages.
    @ViewBuilder
    func shioriGlassCapsule(darkBackground: Bool) -> some View {
        if #available(iOS 26.0, *) {
            if darkBackground {
                self.glassEffect(.regular.tint(Color.black.opacity(0.60)).interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular.tint(Color(uiColor: .systemBackground).opacity(0.75)).interactive(), in: .capsule)
            }
        } else {
            self
                .background(
                    darkBackground
                        ? AnyShapeStyle(Color(white: 0.14).opacity(0.86))
                        : AnyShapeStyle(.ultraThinMaterial),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            darkBackground ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                            lineWidth: 0.6
                        )
                )
        }
    }
}

private struct ShioriReaderZoomSourceModifier: ViewModifier {
    @Environment(\.readerTransition) private var transition
    let id: String
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace = transition?.namespace {
            content.matchedTransitionSource(id: id, in: namespace) { config in
                config.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}
