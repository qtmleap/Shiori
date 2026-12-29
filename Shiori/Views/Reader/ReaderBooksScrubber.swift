import ShioriCore
import SwiftUI
import UIKit

// MARK: - Layout

/// Metrics of the filmstrip scrubber, and the mapping between pages and positions on the strip.
enum BooksScrubberLayout {
    static let stripHeight: CGFloat = 36
    static let stripPadding: CGFloat = 8
    static let containerCornerRadius: CGFloat = 16
    /// Concentric with the container.
    static let stripCornerRadius = containerCornerRadius - stripPadding
    static let handleWidth: CGFloat = 30
    static let handleHeight = stripHeight + 8
    static let handleBorderWidth: CGFloat = 2
    static let cellSpacing: CGFloat = 1.5
    /// Portrait manga page proportion (width / height), so a typical page fills its cell without cropping.
    static let targetCellWidth = stripHeight * 0.70
    /// Bounds the number of thumbnails decoded on wide strips.
    static let maxSampleCount = 22

    /// Number of portrait-proportioned cells that fit the strip.
    static func sampleCount(forStripWidth stripWidth: CGFloat, pageCount: Int) -> Int {
        let fitting = (max(stripWidth, 1) + cellSpacing) / (targetCellWidth + cellSpacing)
        return max(1, min(pageCount, Int(min(fitting, CGFloat(maxSampleCount)))))
    }

    /// Center of the handle (or a bookmark marker) for `page`, keeping the whole handle inside the strip.
    static func centerX(forPage page: Int, pageCount: Int, stripWidth: CGFloat, direction: ReadingDirection) -> CGFloat {
        let clampedWidth = max(stripWidth, 0)
        let effectiveHandleWidth = min(handleWidth, clampedWidth)
        let ratio = pageCount > 1 ? min(max(CGFloat(page) / CGFloat(pageCount - 1), 0), 1) : 0
        let visualRatio = direction == .rtl ? (1.0 - ratio) : ratio
        return effectiveHandleWidth / 2 + visualRatio * max(clampedWidth - effectiveHandleWidth, 0)
    }

    /// Inverse of `centerX`, so the handle stays centered under the finger.
    static func page(atX x: CGFloat, pageCount: Int, stripWidth: CGFloat, direction: ReadingDirection) -> Int {
        let clampedWidth = max(stripWidth, 0)
        let effectiveHandleWidth = min(handleWidth, clampedWidth)
        return ReaderScrubbing.pageIndex(
            atX: x - effectiveHandleWidth / 2,
            width: clampedWidth - effectiveHandleWidth,
            pageCount: pageCount,
            direction: direction,
        )
    }
}

// MARK: - Apple Books Floating Thumbnail Filmstrip Scrubber Pill

struct BooksThumbnailScrubberPill: View {
    let document: EPUBDocument
    let direction: ReadingDirection
    let displayedPage: Int
    let slotLabel: String?
    let isRegularWidth: Bool
    let darkBackground: Bool
    let bookId: String
    let onScrubChanged: (Int) -> Void
    let onScrubEditing: (Bool) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @State private var isDragging = false

    private var pageCount: Int {
        max(document.pageCount, 1)
    }

    /// Evenly-spaced sample page indices in visual left-to-right order (RTL places page 0 on the right).
    private func samplePages(forWidth width: CGFloat) -> [Int] {
        let count = BooksScrubberLayout.sampleCount(forStripWidth: width, pageCount: pageCount)
        guard count > 1 else { return [0] }
        let ascending = (0 ..< count).map { slot in
            Int((Double(slot) / Double(count - 1) * Double(pageCount - 1)).rounded())
        }
        return direction == .rtl ? ascending.reversed() : ascending
    }

    var body: some View {
        VStack(spacing: 8) {
            if let slotLabel {
                Text(slotLabel)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(darkBackground ? Color.white.opacity(0.92) : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        darkBackground
                            ? AnyShapeStyle(Color.black.opacity(0.68))
                            : AnyShapeStyle(.regularMaterial),
                        in: Capsule(),
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                darkBackground ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                                lineWidth: 0.5,
                            ),
                    )
                    .accessibilityIdentifier("reader.hud.pageLabel")
            }

            GeometryReader { geo in
                let stripWidth = max(geo.size.width, 1)

                ZStack(alignment: .topLeading) {
                    filmstrip(width: stripWidth)

                    BooksCurrentPageHandle(
                        document: document,
                        pageIndex: displayedPage,
                        darkBackground: darkBackground,
                        isDragging: isDragging,
                    )
                    .position(x: centerX(forPage: displayedPage, width: stripWidth), y: BooksScrubberLayout.stripHeight / 2)

                    bookmarkMarkers(width: stripWidth)
                }
                .frame(width: stripWidth, height: BooksScrubberLayout.stripHeight)
                // The handle is taller than the strip, so the whole container accepts touches.
                .contentShape(Rectangle().inset(by: -BooksScrubberLayout.stripPadding))
                .gesture(scrubGesture(width: stripWidth))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("ページ")
                .accessibilityValue("\(displayedPage + 1) / \(pageCount)")
                .accessibilityAdjustableAction { adjustDirection in
                    let delta = adjustDirection == .increment ? 1 : -1
                    let target = min(max(displayedPage + delta, 0), pageCount - 1)
                    guard target != displayedPage else { return }
                    onScrubEditing(true)
                    onScrubChanged(target)
                    onScrubEditing(false)
                }
            }
            .frame(height: BooksScrubberLayout.stripHeight)
            .padding(BooksScrubberLayout.stripPadding)
            .booksScrubberGlass(darkBackground: darkBackground)
            .frame(maxWidth: isRegularWidth ? 540 : .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    /// Miniature sample pages, dimmed so they read as a timeline track behind the handle.
    private func filmstrip(width: CGFloat) -> some View {
        HStack(spacing: BooksScrubberLayout.cellSpacing) {
            ForEach(Array(samplePages(forWidth: width).enumerated()), id: \.offset) { _, pageIndex in
                BooksFilmstripThumb(document: document, pageIndex: pageIndex, darkBackground: darkBackground)
            }
        }
        .frame(width: width, height: BooksScrubberLayout.stripHeight)
        .clipShape(RoundedRectangle(cornerRadius: BooksScrubberLayout.stripCornerRadius, style: .continuous))
        .opacity(darkBackground ? 0.72 : 0.80)
    }

    /// Bookmark markers centered on the top edge of the filmstrip.
    @ViewBuilder
    private func bookmarkMarkers(width: CGFloat) -> some View {
        if pageCount > 1 {
            ForEach(libraryStore.readingState.bookmarks(forBookId: bookId)) { mark in
                Circle()
                    .fill(mark.ribbonColor.color)
                    .frame(width: 6, height: 6)
                    .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
                    .position(x: centerX(forPage: mark.pageIndex, width: width), y: 0)
            }
            .allowsHitTesting(false)
        }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let target = page(atX: value.location.x, width: width)
                if !isDragging {
                    isDragging = true
                    onScrubEditing(true)
                }
                onScrubChanged(target)
            }
            .onEnded { value in
                onScrubChanged(page(atX: value.location.x, width: width))
                isDragging = false
                onScrubEditing(false)
            }
    }

    private func centerX(forPage page: Int, width: CGFloat) -> CGFloat {
        BooksScrubberLayout.centerX(forPage: page, pageCount: pageCount, stripWidth: width, direction: direction)
    }

    private func page(atX x: CGFloat, width: CGFloat) -> Int {
        BooksScrubberLayout.page(atX: x, pageCount: pageCount, stripWidth: width, direction: direction)
    }
}

// MARK: - Thumbnails

private struct BooksFilmstripThumb: View {
    let document: EPUBDocument
    let pageIndex: Int
    let darkBackground: Bool

    @State private var thumb: UIImage?

    var body: some View {
        // The image is an overlay so its size never affects the strip's layout, and fits so no page is cropped.
        Rectangle()
            .fill(darkBackground ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
            .overlay {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: BooksScrubberLayout.stripHeight)
            .clipped()
            .task(id: pageIndex) {
                let loaded = await document.loadThumbnail(at: pageIndex, maxDimension: 96)
                guard !Task.isCancelled else { return }
                thumb = loaded
            }
    }
}

/// Elevated card showing the current page, riding on top of the filmstrip.
private struct BooksCurrentPageHandle: View {
    let document: EPUBDocument
    let pageIndex: Int
    let darkBackground: Bool
    let isDragging: Bool

    @State private var loaded: (page: Int, image: UIImage)?

    private var displayedThumb: UIImage? {
        if let loaded, loaded.page == pageIndex {
            return loaded.image
        }
        return document.cachedBestPageImage(at: pageIndex)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        shape
            .fill(Color(white: darkBackground ? 0.16 : 0.96))
            .overlay {
                if let thumb = displayedThumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFit()
                        // Keeps the page's edges clear of the border drawn on top.
                        .padding(BooksScrubberLayout.handleBorderWidth)
                }
            }
            .frame(width: BooksScrubberLayout.handleWidth, height: BooksScrubberLayout.handleHeight)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    isDragging ? Color.accentColor : Color.white,
                    lineWidth: BooksScrubberLayout.handleBorderWidth,
                ),
            )
            // Outer hairline keeps the white border visible on light pages and light glass.
            .overlay(shape.stroke(Color.black.opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            .scaleEffect(isDragging ? 1.08 : 1)
            .animation(.snappy(duration: 0.16), value: isDragging)
            .allowsHitTesting(false)
            .task(id: pageIndex) {
                if let existing = loaded, existing.page == pageIndex {
                    return
                }
                // Matches ScrubPreviewCard's 180px request so both share a single cached decode.
                let decoded = await document.loadThumbnail(at: pageIndex, maxDimension: 180)
                guard !Task.isCancelled else { return }
                if let image = decoded ?? document.cachedBestPageImage(at: pageIndex) {
                    loaded = (pageIndex, image)
                }
            }
    }
}

// MARK: - Container

extension View {
    /// Rounded-rectangle counterpart of `shioriGlassCapsule`, concentric with the filmstrip inside it.
    @ViewBuilder
    fileprivate func booksScrubberGlass(darkBackground: Bool) -> some View {
        let cornerRadius = BooksScrubberLayout.containerCornerRadius
        if #available(iOS 26.0, *) {
            let tint = darkBackground ? Color.black.opacity(0.60) : Color(uiColor: .systemBackground).opacity(0.75)
            glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            background(
                darkBackground
                    ? AnyShapeStyle(Color(white: 0.14).opacity(0.86))
                    : AnyShapeStyle(.ultraThinMaterial),
                in: shape,
            )
            .overlay(
                shape.strokeBorder(
                    darkBackground ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                    lineWidth: 0.6,
                ),
            )
        }
    }
}
