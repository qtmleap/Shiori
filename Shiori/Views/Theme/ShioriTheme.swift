import ShioriCore
import SwiftUI

/// Unified visual design tokens applied across every tab, list, and sheet in Shiori.
struct ShioriPalette {
    let appearance: ShelfAppearance

    var preferredColorScheme: ColorScheme? {
        switch appearance {
            case .walnut: .dark
            case .maple: .light
            case .system: nil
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
            case .walnut: Color(red: 0.14, green: 0.10, blue: 0.07)
            case .maple: Color(red: 0.95, green: 0.91, blue: 0.84)
            case .system: Color(uiColor: .systemGroupedBackground)
        }
    }

    var backgroundBottom: Color {
        switch appearance {
            case .walnut: Color(red: 0.09, green: 0.06, blue: 0.04)
            case .maple: Color(red: 0.90, green: 0.84, blue: 0.75)
            case .system: Color(uiColor: .systemGroupedBackground)
        }
    }

    var surface: Color {
        switch appearance {
            case .walnut: Color(red: 0.21, green: 0.16, blue: 0.12)
            case .maple: Color(red: 0.98, green: 0.96, blue: 0.92)
            case .system: Color(uiColor: .secondarySystemGroupedBackground)
        }
    }

    /// Background of form rows; `nil` keeps the system's.
    var cardRowBackground: Color? {
        isCustomWarmTheme ? surface : nil
    }

    /// Outline of input fields, at least 3:1 on the background and `surface` (WCAG 1.4.11); `nil` keeps the system's
    /// look, which has none.
    var fieldBorder: Color? {
        switch appearance {
            case .walnut: Color(red: 0.53, green: 0.46, blue: 0.38)
            case .maple: Color(red: 0.55, green: 0.45, blue: 0.34)
            case .system: nil
        }
    }

    var tabBarBackground: Color {
        switch appearance {
            case .walnut: Color(red: 0.11, green: 0.08, blue: 0.05)
            case .maple: Color(red: 0.92, green: 0.86, blue: 0.77)
            case .system: Color(uiColor: .systemBackground)
        }
    }

    var primaryText: Color {
        switch appearance {
            case .walnut: Color(red: 0.96, green: 0.93, blue: 0.88)
            case .maple: Color(red: 0.22, green: 0.15, blue: 0.09)
            case .system: .primary
        }
    }

    /// Higher-contrast secondary ink, WCAG AA on every shelf appearance.
    var secondaryText: Color {
        switch appearance {
            case .walnut: Color(red: 0.74, green: 0.68, blue: 0.60)
            case .maple: Color(red: 0.34, green: 0.26, blue: 0.18)
            case .system: Self.systemSecondaryText
        }
    }

    /// The stock secondary label is only about 3.3:1 on the light grouped background, too faint for captions.
    /// UIKit may resolve this off the main thread.
    private static let systemSecondaryText = Color(uiColor: UIColor { @Sendable trait in
        trait.userInterfaceStyle == .dark
            ? .secondaryLabel
            : UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.78)
    })

    /// Ink of the selected tab. The accent alone is only about 3.5:1 on the Maple tab bar.
    var tabSelectionTint: Color {
        appearance == .maple ? Color(red: 0.60, green: 0.22, blue: 0.18) : .accentColor
    }

    /// Ink of chevrons and other quiet marks; still readable on the warm surfaces.
    var tertiaryText: Color {
        switch appearance {
            case .walnut: Color(red: 0.62, green: 0.56, blue: 0.49)
            case .maple: Color(red: 0.42, green: 0.33, blue: 0.24)
            case .system: Color(uiColor: .tertiaryLabel)
        }
    }

    /// Ink of warnings; system orange is unreadable on the warm surfaces.
    var warningText: Color {
        switch appearance {
            case .walnut: Color(red: 1.0, green: 0.70, blue: 0.30)
            case .maple: Color(red: 0.62, green: 0.30, blue: 0.0)
            case .system: .red
        }
    }

    /// Opaque gradient of a cover without artwork.
    var placeholderTop: Color {
        switch appearance {
            case .walnut: Color(red: 0.30, green: 0.23, blue: 0.17)
            case .maple: Color(red: 0.86, green: 0.78, blue: 0.65)
            case .system: Color(uiColor: .systemGray5)
        }
    }

    var placeholderBottom: Color {
        switch appearance {
            case .walnut: Color(red: 0.20, green: 0.15, blue: 0.11)
            case .maple: Color(red: 0.78, green: 0.68, blue: 0.53)
            case .system: Color(uiColor: .systemGray4)
        }
    }

    var backgroundGradient: LinearGradient {
        LinearGradient(
            colors: [backgroundTop, backgroundBottom],
            startPoint: .top,
            endPoint: .bottom,
        )
    }
}

struct ShioriScreenBackgroundModifier: ViewModifier {
    let appearance: ShelfAppearance

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette.isCustomWarmTheme ? .hidden : .automatic)
            .background {
                palette.backgroundGradient.ignoresSafeArea()
            }
            .tint(.accentColor)
            .environment(\.shioriAppearance, appearance)
    }
}

struct ShioriSheetBackgroundModifier: ViewModifier {
    let appearance: ShelfAppearance

    private var palette: ShioriPalette {
        ShioriPalette(appearance: appearance)
    }

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette.isCustomWarmTheme ? .hidden : .automatic)
            .background {
                palette.backgroundGradient.ignoresSafeArea()
            }
            .presentationBackground(palette
                .isCustomWarmTheme ? AnyShapeStyle(palette.backgroundTop) : AnyShapeStyle(.regularMaterial))
            .preferredColorScheme(palette.preferredColorScheme)
            .tint(.accentColor)
            .environment(\.shioriAppearance, appearance)
    }
}

extension EnvironmentValues {
    /// Appearance of the enclosing screen, including a shelf's own override.
    @Entry var shioriAppearance: ShelfAppearance?
}

extension View {
    func shioriScreenStyle(_ appearance: ShelfAppearance) -> some View {
        modifier(ShioriScreenBackgroundModifier(appearance: appearance))
    }

    func shioriSheetStyle(_ appearance: ShelfAppearance) -> some View {
        modifier(ShioriSheetBackgroundModifier(appearance: appearance))
    }

    func shioriCardRow(_ appearance: ShelfAppearance) -> some View {
        listRowBackground(ShioriPalette(appearance: appearance).cardRowBackground)
    }

    /// Applies a centered readable horizontal content margin for Form/List on iPad (regular width) only.
    /// Completely untouched (no-op) on iPhone (compact width).
    func shioriReadableScrollWidth(maxWidth: CGFloat = ShioriLayout.readableMaxWidth) -> some View {
        modifier(ShioriReadableScrollWidthModifier(maxWidth: maxWidth))
    }
}

/// Shared responsive layout tokens for iPhone landscape and iPad; iPhone portrait keeps its fixed columns.
enum ShioriLayout {
    static let readableMaxWidth: CGFloat = 700
    static let iPadTargetCoverWidth: CGFloat = 144
    static let gridSpacing: CGFloat = 14
    static let horizontalPadding: CGFloat = 16

    static let compactTargetCoverWidth: CGFloat = 128
    /// Widest content still treated as an iPhone in portrait.
    static let compactPortraitMaxWidth: CGFloat = 540

    /// Adaptive grid/shelf column count: 3 on iPhone portrait, 4-6 on iPhone landscape, ~5 on iPad portrait and
    /// ~7 on iPad landscape.
    static func columnCount(for availableWidth: CGFloat, isRegular: Bool) -> Int {
        guard isRegular else {
            guard availableWidth > compactPortraitMaxWidth else { return 3 }
            return max(4, min(fittingColumns(in: availableWidth, coverWidth: compactTargetCoverWidth), 6))
        }
        let width = availableWidth > 100 ? availableWidth : 820
        let usable = max(width - horizontalPadding * 2, iPadTargetCoverWidth)
        let raw = Int(floor((usable + gridSpacing) / (iPadTargetCoverWidth + gridSpacing)))
        return max(4, min(raw, 8))
    }

    /// Page thumbnail columns: 3 on iPhone portrait, more wherever there is room.
    static func thumbnailColumnCount(for availableWidth: CGFloat, isRegular: Bool) -> Int {
        guard isRegular || availableWidth > compactPortraitMaxWidth else { return 3 }
        return max(4, min(fittingColumns(in: availableWidth, coverWidth: compactTargetCoverWidth), 8))
    }

    private static func fittingColumns(in availableWidth: CGFloat, coverWidth: CGFloat) -> Int {
        let usable = max(availableWidth - horizontalPadding * 2, coverWidth)
        return Int(floor((usable + gridSpacing) / (coverWidth + gridSpacing)))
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
        if #available(iOS 26.0, *) {
            return "plus"
        }
        return "plus.circle"
    }

    static var more: String {
        if #available(iOS 26.0, *) {
            return "ellipsis"
        }
        return "ellipsis.circle"
    }

    static var sort: String {
        if #available(iOS 26.0, *) {
            return "arrow.up.arrow.down"
        }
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

extension EnvironmentValues {
    @Entry var readerTransition: ReaderTransitionContext?
}

extension View {
    /// Marks a book cover as a matched zoom transition source on iOS 18+ (Apple Books-style float-up open).
    func shioriReaderZoomSource(id: String, cornerRadius: CGFloat = 6) -> some View {
        modifier(ShioriReaderZoomSourceModifier(id: id, cornerRadius: cornerRadius))
    }

    /// Presents the reader with a matched zoom transition from the tapped book cover on iOS 18+.
    /// Built-in zoom interactive dismiss gestures (including left-edge swipe back) are disabled so
    /// RTL manga page-turns from the left edge never conflict; downward-only dismiss is handled by `PageCurlContainer`.
    @ViewBuilder
    func shioriReaderZoomDestination(sourceID: String, namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            navigationTransition(.zoom(sourceID: sourceID, in: namespace))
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
                glassEffect(.regular.tint(Color.black.opacity(0.60)).interactive(), in: .capsule)
            } else {
                glassEffect(.regular.tint(Color(uiColor: .systemBackground).opacity(0.75)).interactive(), in: .capsule)
            }
        } else {
            background(
                darkBackground
                    ? AnyShapeStyle(Color(white: 0.14).opacity(0.86))
                    : AnyShapeStyle(.ultraThinMaterial),
                in: Capsule(),
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        darkBackground ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                        lineWidth: 0.6,
                    ),
            )
        }
    }
}

private struct ShioriReaderZoomSourceModifier: ViewModifier {
    @Environment(\.readerTransition) private var transition
    let id: String
    let cornerRadius: CGFloat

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
