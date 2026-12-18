import ShioriCore
import SwiftUI
import UIKit

/// Seamless vertical scroll (Webtoon) reader mode inspired by Kotatsu.
///
/// - The visible page is tracked with iOS 17 `scrollPosition(id:)` (no `onAppear` side effects from off-screen cells).
/// - Each cell loads through the document's async loader in a structured `.task`, and releases its bitmap in
///   `.onDisappear`, so memory stays bounded however long the chapter is.
/// - Cell height is reserved from the known page aspect ratio so the scroll position never jumps on load.
struct WebtoonReaderView: View {
    let document: EPUBDocument
    @Binding var currentPage: Int
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    let onToggleHUD: () -> Void
    var onUserScroll: (() -> Void)? = nil

    @State private var scrolledID: Int?

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 0) {
                ForEach(0..<document.pageCount, id: \.self) { index in
                    WebtoonPageCell(
                        document: document,
                        pageIndex: index,
                        marginCropEnabled: marginCropEnabled,
                        colorAdjustment: colorAdjustment,
                        darkBackground: darkBackground,
                        onToggleHUD: onToggleHUD
                    )
                    .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrolledID, anchor: .top)
        .ignoresSafeArea()
        .background(darkBackground ? Color.black : Color.white)
        .onAppear {
            // Pages are as wide as the screen, so decode at the screen's native pixel width.
            EPUBDocument.defaultPageMaxPixelDimension = UIScreen.main.nativeBounds.width
            scrolledID = currentPage
        }
        .onDisappear {
            let native = UIScreen.main.nativeBounds
            EPUBDocument.defaultPageMaxPixelDimension = max(native.width, native.height)
        }
        .onChange(of: scrolledID) { oldID, newID in
            if let newID, newID != currentPage {
                currentPage = newID
                if oldID != nil {
                    onUserScroll?()
                }
            }
        }
        .onChange(of: currentPage) { _, newPage in
            // Slider / thumbnail jumps drive the scroll position.
            if scrolledID != newPage { scrolledID = newPage }
        }
    }
}

private struct WebtoonPageCell: View {
    let document: EPUBDocument
    let pageIndex: Int
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    let onToggleHUD: () -> Void
    var onUserScroll: (() -> Void)? = nil

    @State private var renderedImage: UIImage?

    private static let fallbackAspect: CGFloat = 0.7

    private var needsProcessing: Bool {
        marginCropEnabled || !colorAdjustment.isDefault
    }

    private struct TaskKey: Hashable {
        let page: Int
        let crop: Bool
        let adjustment: ColorAdjustment
    }

    var body: some View {
        Group {
            if document.pages.indices.contains(pageIndex),
               case .text(let title, let text) = document.pages[pageIndex].content {
                ReflowableTextView(
                    title: title,
                    text: text,
                    darkBackground: darkBackground,
                    warmth: colorAdjustment.warmth,
                    onCenterTap: onToggleHUD
                )
                .frame(minHeight: 420)
            } else if let renderedImage {
                Image(uiImage: renderedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onToggleHUD()
                    }
            } else {
                // Reserve the real height when the aspect ratio is already known (no scroll jump when the bitmap arrives).
                let aspect = document.pageAspectRatio(at: pageIndex) ?? Self.fallbackAspect
                Rectangle()
                    .fill(darkBackground ? Color(white: 0.1) : Color(white: 0.94))
                    .frame(maxWidth: .infinity)
                    .aspectRatio(max(aspect, 0.05), contentMode: .fit)
                    .overlay(ProgressView())
            }
        }
        .task(id: TaskKey(page: pageIndex, crop: marginCropEnabled, adjustment: colorAdjustment)) {
            await loadImage()
        }
        .onDisappear {
            // Release the bitmap as soon as the cell leaves the viewport; the document's NSCache still serves a fast reload.
            renderedImage = nil
        }
    }

    private func loadImage() async {
        guard document.pages.indices.contains(pageIndex),
              case .image = document.pages[pageIndex].content else { return }

        if !needsProcessing, let cached = document.cachedPageImage(at: pageIndex) {
            renderedImage = cached
            return
        }

        // Tall strips are limited by their height, so ask for enough pixels to keep the width native.
        let nativeWidth = UIScreen.main.nativeBounds.width
        var maxPixel = EPUBDocument.defaultPageMaxPixelDimension
        if let aspect = document.pageAspectRatio(at: pageIndex), aspect > 0, aspect < 1 {
            maxPixel = min(4096, max(maxPixel, nativeWidth / aspect))
        }
        guard let base = await document.loadPageImage(at: pageIndex, maxPixelDimension: maxPixel),
              !Task.isCancelled else { return }

        guard needsProcessing else {
            renderedImage = base
            return
        }

        let crop = marginCropEnabled
        let adjustment = colorAdjustment
        let key = "\(document.url.lastPathComponent)-\(pageIndex)"
        let processed: UIImage = await Task.detached(priority: .userInitiated) {
            var image = base
            if crop {
                image = ImageProcessor.shared.cropMargins(of: image, cacheKey: key)
            }
            if !adjustment.isDefault {
                image = ImageProcessor.shared.apply(adjustment: adjustment, to: image)
            }
            return image
        }.value
        guard !Task.isCancelled else { return }
        renderedImage = processed
    }
}
