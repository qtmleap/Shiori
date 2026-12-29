import ShioriCore
import SwiftUI
import UIKit

/// The chapter line of the HUD, left out when it only repeats the book title.
enum ReaderHUDSubtitle {
    static func distinct(chapter: String?, title: String) -> String? {
        guard let chapter, !normalized(chapter).isEmpty, normalized(chapter) != normalized(title) else { return nil }
        return chapter
    }

    /// Case and width folded, without spaces and without trailing publisher or edition brackets. A bracketed bare
    /// number is a volume, so it stays.
    private static func normalized(_ value: String) -> String {
        var text = value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let close = text.last, let open = ["）": "（", ")": "(", "】": "【", "]": "["][String(close)],
              let start = text.range(of: open, options: .backwards)?.lowerBound, start != text.startIndex
        {
            let inner = text[text.index(after: start) ..< text.index(before: text.endIndex)]
            if Int(inner) != nil {
                break
            }
            text = String(text[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.filter { !$0.isWhitespace }
    }
}

struct HUDIconButton: View {
    let systemName: String
    var isActive: Bool = false
    var tint: Color?
    let label: LocalizedStringKey
    var identifier: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                .foregroundStyle(isActive ? .white : (tint ?? .primary))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier ?? "")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

struct ReaderTopBar<PopoverContent: View>: View {
    let title: String
    let chapter: String?
    let slotLabel: String?
    let interactionMode: ReaderInteractionMode
    let isRegularWidth: Bool
    let darkBackground: Bool
    let isDoublePageActive: Bool
    let spreadShift: Bool
    /// The loupe magnifies the paged canvas only, so Webtoon mode has no button for it.
    let showLoupeButton: Bool
    let loupeModeActive: Bool
    let bookmarkColor: Color?
    let hasBookmark: Bool
    @Binding var showingSettings: Bool
    let onBack: () -> Void
    let onShowThumbnails: () -> Void
    let onToggleSpreadShift: () -> Void
    let onToggleLoupe: () -> Void
    let onBookmark: () -> Void
    /// Searches the text of the book; `nil` for books made of images only.
    let onSearch: (() -> Void)?
    @ViewBuilder let popoverContent: () -> PopoverContent

    private var distinctChapterSubtitle: String? {
        ReaderHUDSubtitle.distinct(chapter: chapter, title: title)
    }

    var body: some View {
        switch interactionMode {
            case .books:
                booksFloatingTopBar
            case .kindle:
                kindleTopBar
            case .iBunkoS:
                iBunkoTopBar
        }
    }

    // MARK: Apple Books style — floating Liquid Glass capsule clusters + trailing page badge

    private var booksFloatingTopBar: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HStack(spacing: 12) {
                // Left floating capsule: Back + Pages/TOC
                HStack(spacing: 2) {
                    glassCapsuleIcon(
                        systemName: "chevron.left", label: "戻る", identifier: "reader.hud.back", action: onBack,
                    )
                    glassCapsuleIcon(systemName: "list.bullet", label: "ページ一覧", action: onShowThumbnails)
                }
                .padding(.horizontal, 4)
                .shioriGlassCapsule(darkBackground: darkBackground)

                Spacer(minLength: 8)

                // Right floating capsule: [Spread Offset] + AA (Settings) + Magnifying Glass (Loupe) + Bookmark
                HStack(spacing: 2) {
                    if isDoublePageActive {
                        glassCapsuleIcon(
                            systemName: "rectangle.2.swap",
                            isActive: spreadShift,
                            label: "見開きズレ補正",
                            action: onToggleSpreadShift,
                        )
                        .help("見開きズレ補正")
                    }

                    glassCapsuleIcon(systemName: "textformat.size", label: "リーダー設定", identifier: "reader.hud.settings") {
                        showingSettings = true
                    }
                    .popover(isPresented: Binding(
                        get: { showingSettings && isRegularWidth },
                        set: { showingSettings = $0 },
                    ), arrowEdge: .top) {
                        popoverContent()
                    }

                    if let onSearch {
                        glassCapsuleIcon(systemName: "magnifyingglass", label: "本文を検索", action: onSearch)
                    }

                    if showLoupeButton {
                        glassCapsuleIcon(
                            // Next to the search button the plain glass would be ambiguous.
                            systemName: onSearch == nil ? "magnifyingglass" : "plus.magnifyingglass",
                            isActive: loupeModeActive,
                            label: "ルーペ",
                            action: onToggleLoupe,
                        )
                    }

                    glassCapsuleIcon(
                        systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                        tint: bookmarkColor,
                        label: "しおり",
                        identifier: "reader.hud.bookmark",
                        action: onBookmark,
                    )
                }
                .padding(.horizontal, 4)
                .shioriGlassCapsule(darkBackground: darkBackground)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(alignment: .top) {
            LinearGradient(
                colors: [
                    (darkBackground ? Color.black : Color(uiColor: .systemBackground)).opacity(0.42),
                    .clear,
                ],
                startPoint: .top,
                endPoint: .bottom,
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    private func glassCapsuleIcon(
        systemName: String,
        isActive: Bool = false,
        tint: Color? = nil,
        label: LocalizedStringKey,
        identifier: String? = nil,
        action: @escaping () -> Void,
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.medium))
                // The capsule has a fixed height; the largest text sizes would spill out of it.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(isActive ? Color.accentColor : (tint ?? .primary))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier ?? "")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    // MARK: Kindle style — minimal translucent bar with Aa & Bookmark

    private var kindleTopBar: some View {
        HStack(spacing: 4) {
            HUDIconButton(systemName: "chevron.left", label: "戻る", identifier: "reader.hud.back", action: onBack)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = distinctChapterSubtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isDoublePageActive {
                HUDIconButton(
                    systemName: "rectangle.2.swap",
                    isActive: spreadShift,
                    label: "見開きズレ補正",
                    action: onToggleSpreadShift,
                )
                .help("見開きズレ補正")
            }

            searchButton

            HUDIconButton(systemName: "textformat.size", label: "リーダー設定", identifier: "reader.hud.settings") {
                showingSettings = true
            }
            .popover(isPresented: Binding(
                get: { showingSettings && isRegularWidth },
                set: { showingSettings = $0 },
            ), arrowEdge: .top) {
                popoverContent()
            }

            HUDIconButton(
                systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                tint: bookmarkColor,
                label: "しおり",
                identifier: "reader.hud.bookmark",
                action: onBookmark,
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            barBackground
        }
    }

    // MARK: iBunkoS style — classic full-featured Japanese reader top bar

    private var iBunkoTopBar: some View {
        HStack(spacing: 4) {
            HUDIconButton(systemName: "chevron.left", label: "戻る", identifier: "reader.hud.back", action: onBack)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = distinctChapterSubtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isDoublePageActive {
                HUDIconButton(
                    systemName: "rectangle.2.swap",
                    isActive: spreadShift,
                    label: "見開きズレ補正",
                    action: onToggleSpreadShift,
                )
                .help("見開きズレ補正")
            }

            searchButton

            if showLoupeButton {
                HUDIconButton(
                    systemName: "plus.magnifyingglass",
                    isActive: loupeModeActive,
                    label: "ルーペ",
                    action: onToggleLoupe,
                )
            }

            HUDIconButton(
                systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                tint: bookmarkColor,
                label: "しおり",
                identifier: "reader.hud.bookmark",
                action: onBookmark,
            )

            HUDIconButton(systemName: "slider.horizontal.3", label: "リーダー設定", identifier: "reader.hud.settings") {
                showingSettings = true
            }
            .popover(isPresented: Binding(
                get: { showingSettings && isRegularWidth },
                set: { showingSettings = $0 },
            ), arrowEdge: .top) {
                popoverContent()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            barBackground
        }
    }

    @ViewBuilder
    private var searchButton: some View {
        if let onSearch {
            HUDIconButton(systemName: "magnifyingglass", label: "本文を検索", action: onSearch)
        }
    }

    @ViewBuilder
    private var barBackground: some View {
        if isRegularWidth {
            (darkBackground ? Color(white: 0.10).opacity(0.95) : Color(uiColor: .systemBackground).opacity(0.96))
                .ignoresSafeArea(edges: .top)
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: .top)
        }
    }
}
