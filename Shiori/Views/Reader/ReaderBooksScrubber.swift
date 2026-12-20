import ShioriCore
import SwiftUI
import UIKit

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

    private var pageCount: Int { max(document.pageCount, 1) }

    private var sampleCount: Int {
        min(pageCount, isRegularWidth ? 14 : 9)
    }

    /// Evenly-spaced sample page indices in visual left-to-right order (RTL places page 0 on the right).
    private var samplePages: [Int] {
        let count = sampleCount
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
            }

            GeometryReader { geo in
                let stripWidth = max(geo.size.width, 1)
                let ratio = pageCount > 1 ? CGFloat(displayedPage) / CGFloat(pageCount - 1) : 0
                let visualRatio = direction == .rtl ? (1.0 - ratio) : ratio
                let lensWidth = max(22, min(36, stripWidth / CGFloat(max(sampleCount, 1))))
                let usableTravel = max(0, stripWidth - lensWidth)
                let lensX = visualRatio * usableTravel + lensWidth / 2

                ZStack(alignment: .leading) {
                    // Miniature page filmstrip
                    HStack(spacing: 2) {
                        ForEach(Array(samplePages.enumerated()), id: \.offset) { _, pageIndex in
                            BooksFilmstripThumb(document: document, pageIndex: pageIndex, darkBackground: darkBackground)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                    // Bookmark markers along top edge of filmstrip
                    let marks = libraryStore.readingState.bookmarks(forBookId: bookId)
                    if !marks.isEmpty && pageCount > 1 {
                        ForEach(marks) { mark in
                            let markRatio = CGFloat(mark.pageIndex) / CGFloat(pageCount - 1)
                            let markVisual = direction == .rtl ? (1.0 - markRatio) : markRatio
                            Circle()
                                .fill(mark.ribbonColor.color)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1))
                                .position(x: markVisual * stripWidth, y: 2)
                        }
                        .allowsHitTesting(false)
                    }

                    // Current position high-contrast lens frame
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor.opacity(isDragging ? 0.24 : 0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2),
                        )
                        .shadow(color: .black.opacity(0.45), radius: 2.5, y: 1)
                        .frame(width: lensWidth, height: geo.size.height + 4)
                        .position(x: lensX, y: geo.size.height / 2)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let target = pageIndex(forX: value.location.x, width: stripWidth)
                            if !isDragging {
                                isDragging = true
                                onScrubEditing(true)
                            }
                            onScrubChanged(target)
                        }
                        .onEnded { value in
                            let target = pageIndex(forX: value.location.x, width: stripWidth)
                            onScrubChanged(target)
                            isDragging = false
                            onScrubEditing(false)
                        },
                )
            }
            .frame(height: 36)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .shioriGlassCapsule(darkBackground: darkBackground)
            .frame(maxWidth: isRegularWidth ? 540 : .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private func pageIndex(forX x: CGFloat, width: CGFloat) -> Int {
        guard pageCount > 1 else { return 0 }
        let clamped = min(max(x / max(width, 1), 0), 1)
        let logical = direction == .rtl ? (1.0 - clamped) : clamped
        return min(max(Int((logical * CGFloat(pageCount - 1)).rounded()), 0), pageCount - 1)
    }
}

private struct BooksFilmstripThumb: View {
    let document: EPUBDocument
    let pageIndex: Int
    let darkBackground: Bool

    @State private var thumb: UIImage?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(darkBackground ? Color.white.opacity(0.10) : Color.black.opacity(0.08))
            if let thumb {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: pageIndex) {
            let loaded = await document.loadThumbnail(at: pageIndex, maxDimension: 96)
            guard !Task.isCancelled else { return }
            thumb = loaded
        }
    }
}
