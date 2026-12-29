import ShioriCore
import SwiftUI
import UIKit

// MARK: - Kindle & iBunkoS Bottom Bar (no redundant Trim Margins button)

struct ReaderBottomBar: View {
    let pageCount: Int
    let direction: ReadingDirection
    let displayedPage: Int
    let slotLabel: String
    /// Reading progress (0...1) of the page on screen, not of the scrub target.
    let progressRatio: Double
    let interactionMode: ReaderInteractionMode
    let isRegularWidth: Bool
    let darkBackground: Bool
    let showLoupeButton: Bool
    let loupeModeActive: Bool
    let bookId: String
    let onScrubChanged: (Int) -> Void
    let onScrubEditing: (Bool) -> Void
    let onShowThumbnails: () -> Void
    let onToggleLoupe: () -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @ScaledMetric(relativeTo: .caption) private var sliderHeight: CGFloat = 36

    var body: some View {
        VStack(spacing: 8) {
            if interactionMode == .kindle {
                HStack(spacing: 8) {
                    HUDIconButton(systemName: "list.bullet", label: "ページ一覧", action: onShowThumbnails)

                    sliderRow

                    if showLoupeButton {
                        HUDIconButton(
                            systemName: "plus.magnifyingglass",
                            isActive: loupeModeActive,
                            label: "ルーペ",
                            action: onToggleLoupe,
                        )
                    }
                }

                let pct = ReadingProgressMath.displayPercent(progress: progressRatio, isCompleted: progressRatio >= 1)
                Text("P.\(slotLabel)  •  \(pct)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("reader.hud.pageLabel")
            } else {
                sliderRow

                ZStack {
                    HStack {
                        Button(action: onShowThumbnails) {
                            Label("ページ一覧", systemImage: "square.grid.3x3")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .foregroundStyle(.primary)

                        Spacer()
                    }

                    Text(slotLabel)
                        .font(.caption.monospacedDigit().weight(.bold))
                        .accessibilityIdentifier("reader.hud.pageLabel")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            if isRegularWidth {
                (darkBackground ? Color(white: 0.10).opacity(0.95) : Color(uiColor: .systemBackground).opacity(0.96))
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private var sliderRow: some View {
        HStack(spacing: 10) {
            Text(direction == .rtl ? "\(pageCount)" : "1")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            ZStack {
                bookmarkDots
                Slider(
                    value: Binding(
                        get: { Double(displayedPage) },
                        set: { onScrubChanged(Int($0.rounded())) },
                    ),
                    in: 0 ... Double(max(pageCount - 1, 1)),
                    step: 1,
                    onEditingChanged: onScrubEditing,
                )
                .tint(Color.accentColor)
                .environment(\.layoutDirection, direction == .rtl ? .rightToLeft : .leftToRight)
                .accessibilityLabel("ページ")
                .accessibilityValue("\(displayedPage + 1) / \(max(pageCount, 1))")
            }
            .frame(minHeight: sliderHeight)

            Text(direction == .rtl ? "1" : "\(pageCount)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    /// Bookmark position dots aligned to the actual UISlider thumb travel range (inset 14pt).
    @ViewBuilder
    private var bookmarkDots: some View {
        let marks = libraryStore.readingState.bookmarks(forBookId: bookId)
        if !marks.isEmpty && pageCount > 1 {
            GeometryReader { trackGeo in
                let thumbInset: CGFloat = 14
                let usableWidth = max(1, trackGeo.size.width - thumbInset * 2)
                ForEach(marks) { mark in
                    let ratio = CGFloat(mark.pageIndex) / CGFloat(max(pageCount - 1, 1))
                    let xPos = direction == .rtl
                        ? thumbInset + usableWidth * (1.0 - ratio)
                        : thumbInset + usableWidth * ratio
                    Circle()
                        .fill(mark.ribbonColor.color)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().stroke(.white.opacity(0.85), lineWidth: 1))
                        .position(x: xPos, y: trackGeo.size.height / 2 - 14)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

struct ScrubPreviewCard: View {
    let thumb: UIImage?
    let page: Int
    let pageCount: Int
    let chapter: String?

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.6))
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(4)
                }
            }
            .frame(width: 96, height: 136)

            Text("P.\(page + 1) / \(pageCount)")
                .font(.caption.monospacedDigit().weight(.bold))
            if let chapter {
                Text(chapter)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}
