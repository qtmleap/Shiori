import ShioriCore
import SwiftUI
import UIKit

// MARK: - Cell

/// One page of the filmstrip; the active page is larger and sharper.
struct BooksPhotosFilmstripCell: View {
    /// Becoming active asks for a sharper thumbnail of the same page.
    private struct LoadRequest: Equatable {
        let page: Int
        let isActive: Bool
    }

    let pageIndex: Int
    let isActive: Bool
    let isUserScrolling: Bool
    let bookmarkColor: Color?
    let document: EPUBDocument
    let darkBackground: Bool
    let onTap: () -> Void

    /// Keeps the page next to its image, so a reused cell never shows another page.
    @State private var loaded: (page: Int, image: UIImage)?

    private var displayedImage: UIImage? {
        if let loaded, loaded.page == pageIndex {
            return loaded.image
        }
        return isActive ? document.cachedBestPageImage(at: pageIndex) : nil
    }

    private var placeholderColor: Color {
        guard !isActive else { return Color(white: darkBackground ? 0.16 : 0.96) }
        return darkBackground ? .white.opacity(0.10) : .black.opacity(0.08)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isActive ? 6 : 3, style: .continuous)
        shape
            .fill(placeholderColor)
            // An overlay never affects the layout, and fitting the image never crops the page.
            .overlay {
                if let image = displayedImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(isActive ? BooksScrubberLayout.activeBorderWidth : 0)
                }
            }
            .frame(
                width: isActive ? BooksScrubberLayout.activeWidth : BooksScrubberLayout.inactiveWidth,
                height: isActive ? BooksScrubberLayout.activeHeight : BooksScrubberLayout.inactiveHeight,
            )
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(isUserScrolling ? Color.accentColor : .white, lineWidth: BooksScrubberLayout.activeBorderWidth)
                    .opacity(isActive ? 1 : 0),
            )
            // Outer hairline keeps the white border visible on light pages and light glass.
            .overlay(shape.stroke(Color.black.opacity(isActive ? 0.35 : 0), lineWidth: 0.5))
            .shadow(color: .black.opacity(isActive ? 0.35 : 0), radius: isActive ? 3 : 0, y: 1)
            .opacity(isActive ? 1 : (darkBackground ? 0.72 : 0.80))
            .overlay(alignment: .topTrailing) { bookmarkBadge }
            .padding(.horizontal, isActive ? BooksScrubberLayout.activeHorizontalPadding : 0)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .animation(.snappy(duration: 0.20), value: isActive)
            .task(id: LoadRequest(page: pageIndex, isActive: isActive)) { await loadThumbnail() }
    }

    @ViewBuilder
    private var bookmarkBadge: some View {
        if let bookmarkColor {
            Circle()
                .fill(bookmarkColor)
                .frame(width: 6, height: 6)
                .padding(1)
                .background(.white, in: Circle())
                .padding(isActive ? BooksScrubberLayout.activeBorderWidth + 1 : 1)
        }
    }

    private func loadThumbnail() async {
        // An inactive cell keeps whatever it already shows.
        guard isActive || loaded?.page != pageIndex else { return }
        // 180px matches ScrubPreviewCard's request, so both share a single cached decode.
        let decoded = await document.loadThumbnail(at: pageIndex, maxDimension: isActive ? 180 : 96)
        guard !Task.isCancelled else { return }
        if let image = decoded ?? (isActive ? document.cachedBestPageImage(at: pageIndex) : nil) {
            loaded = (pageIndex, image)
        }
    }
}

// MARK: - Container

extension View {
    /// Rounded-rectangle counterpart of `shioriGlassCapsule`, concentric with the filmstrip inside it.
    @ViewBuilder
    func booksScrubberGlass(darkBackground: Bool) -> some View {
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
