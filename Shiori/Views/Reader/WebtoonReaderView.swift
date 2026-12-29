import ShioriCore
import SwiftUI
import UIKit

/// Seamless vertical scroll (Webtoon) reader mode inspired by Kotatsu.
///
/// - Image books use scrollPosition. Books with text also track the visible fraction of each inline chapter.
/// - Each cell loads through the document's async loader in a structured `.task`, and releases its bitmap in
///   `.onDisappear`, so memory stays bounded however long the chapter is.
/// - Cell height is reserved from the known page aspect ratio so the scroll position never jumps on load.
struct WebtoonReaderView: View {
    let document: EPUBDocument
    @Binding var currentPage: Int
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    var textStyle: TextReadingStyle = .init()
    var textLayoutOptions: TextLayoutOptions = .init()
    var textProgressStore: TextProgressStore?
    let onToggleHUD: () -> Void
    var onUserScroll: (() -> Void)?
    /// The reader moved inside a text chapter (the position is already in `textProgressStore`).
    var onTextProgressChanged: (() -> Void)?
    /// The highest page on screen changed by scrolling; the top-anchored `currentPage` can lag behind it.
    var onMaxVisiblePageChanged: ((Int) -> Void)?
    /// An explicit move to a saved position, possibly inside the chapter already on screen.
    var jumpRequest: ReaderJumpRequest?

    @State private var scrolledID: Int?
    @State private var textPages: Set<Int>?
    @State private var hasScrolled = false
    @State private var isLastPageVisible = false

    var body: some View {
        ZStack {
            if let textPages {
                if textPages.isEmpty {
                    imageFeed
                } else {
                    WebtoonTextFeed(
                        pageCount: document.pageCount,
                        textPages: textPages,
                        currentPage: $currentPage,
                        style: textStyle,
                        layoutOptions: textLayoutOptions,
                        progressStore: textProgressStore,
                        onUserScroll: onUserScroll,
                        cell: cell,
                        onTextProgressChanged: onTextProgressChanged,
                        onMaxVisiblePageChanged: onMaxVisiblePageChanged,
                        jumpRequest: jumpRequest,
                    )
                }
            }
        }
        .ignoresSafeArea()
        .background(darkBackground ? Color.black : Color.white)
        .onAppear {
            // Pages are as wide as the screen, so decode at the screen's native pixel width.
            EPUBDocument.defaultPageMaxPixelDimension = UIScreen.main.nativeBounds.width
            textPages = document.textPageIndices()
        }
        .onDisappear {
            let native = UIScreen.main.nativeBounds
            EPUBDocument.defaultPageMaxPixelDimension = max(native.width, native.height)
        }
    }

    private func cell(_ index: Int) -> some View {
        WebtoonPageCell(
            document: document,
            pageIndex: index,
            marginCropEnabled: marginCropEnabled,
            colorAdjustment: colorAdjustment,
            darkBackground: darkBackground,
            textStyle: textStyle,
            textLayoutOptions: textLayoutOptions,
            textProgressStore: textProgressStore,
            onToggleHUD: onToggleHUD,
            onTextProgressChanged: onTextProgressChanged,
            jumpRequest: jumpRequest,
        )
    }

    private var imageFeed: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 0) {
                ForEach(0 ..< document.pageCount, id: \.self) { index in
                    cell(index)
                        .background {
                            if index == document.pageCount - 1 {
                                lastPageProbe
                            }
                        }
                        .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollPosition(id: $scrolledID, anchor: .top)
        .onAppear { scrolledID = currentPage }
        .simultaneousGesture(DragGesture().onChanged { value in
            if abs(value.translation.height) > abs(value.translation.width) {
                hasScrolled = true
            }
        })
        // Only after a scroll: a final page that is visible merely because the book opened there does not count.
        .onChange(of: hasScrolled && isLastPageVisible) { _, reached in
            if reached {
                onMaxVisiblePageChanged?(document.pageCount - 1)
            }
        }
        .onChange(of: scrolledID) { oldID, newID in
            if let newID, newID != currentPage {
                currentPage = newID
                if oldID != nil {
                    hasScrolled = true
                    onUserScroll?()
                }
            }
        }
        .onChange(of: currentPage) { _, newPage in
            // Slider / thumbnail jumps drive the scroll position.
            if scrolledID != newPage {
                scrolledID = newPage
            }
        }
        .onChange(of: jumpRequest) { _, request in
            if let request, scrolledID != request.pageIndex {
                scrolledID = request.pageIndex
            }
        }
    }

    private var lastPageProbe: some View {
        GeometryReader { page in
            let viewport = page.bounds(of: .scrollView)
            let isVisible = viewport.map { $0.minY < page.size.height && $0.maxY > 0 } ?? false
            Color.clear
                .onChange(of: isVisible, initial: true) { _, visible in
                    isLastPageVisible = visible
                }
                .onDisappear { isLastPageVisible = false }
        }
    }
}

/// How many pixels a Webtoon cell needs along the longest side of its page.
enum WebtoonResolutionPolicy {
    private static let pixelLimit: CGFloat = 4096

    /// - Parameter aspectRatio: Width / height of the page; `nil` while unknown.
    static func targetMaxPixelDimension(
        viewportPixelWidth: CGFloat,
        defaultMaxPixel: CGFloat,
        aspectRatio: CGFloat?,
    ) -> CGFloat {
        var target = max(defaultMaxPixel, viewportPixelWidth)
        // Tall strips are limited by their height, so ask for enough pixels to keep the width native.
        if let aspectRatio, aspectRatio > 0, aspectRatio < 1 {
            target = max(target, viewportPixelWidth / aspectRatio)
        }
        return min(target, pixelLimit)
    }
}

private struct WebtoonPageCell: View {
    let document: EPUBDocument
    let pageIndex: Int
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let darkBackground: Bool
    let textStyle: TextReadingStyle
    let textLayoutOptions: TextLayoutOptions
    let textProgressStore: TextProgressStore?
    let onToggleHUD: () -> Void
    let onTextProgressChanged: (() -> Void)?
    let jumpRequest: ReaderJumpRequest?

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
               case let .text(title, text, rubyAnnotations) = document.pages[pageIndex].content
            {
                textCell(title: title, text: text, rubyAnnotations: rubyAnnotations)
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

    /// Vertical writing: a screen-high chapter strip that scrolls sideways (right to left) inside the vertical feed.
    /// Horizontal writing: the full chapter flows inline at its natural height.
    @ViewBuilder
    private func textCell(title: String?, text: String, rubyAnnotations: [EPUBRubyAnnotation]) -> some View {
        let palette = TextChapterPalette(darkBackground: darkBackground, warmth: colorAdjustment.warmth)
        if textStyle.vertical {
            TextChapterRepresentable(
                pageIndex: pageIndex,
                title: title,
                text: text,
                style: textStyle,
                palette: palette,
                progressStore: textProgressStore,
                onTap: onToggleHUD,
                onProgressChanged: onTextProgressChanged,
                rubyAnnotations: rubyAnnotations,
                layoutOptions: textLayoutOptions,
                jumpRequest: jumpRequest,
            )
            .containerRelativeFrame(.vertical)
        } else {
            ReflowableTextView(
                title: title,
                text: text,
                style: textStyle,
                palette: palette,
                isScrollable: false,
                onCenterTap: onToggleHUD,
                rubyAnnotations: rubyAnnotations,
                layoutOptions: textLayoutOptions,
            )
            .frame(minHeight: 420)
        }
    }

    private func targetMaxPixelDimension() -> CGFloat {
        let screen = UIScreen.main
        // `nativeBounds` stays portrait; `bounds` follows a landscape iPad.
        return WebtoonResolutionPolicy.targetMaxPixelDimension(
            viewportPixelWidth: max(screen.nativeBounds.width, screen.bounds.width * screen.scale),
            defaultMaxPixel: EPUBDocument.defaultPageMaxPixelDimension,
            aspectRatio: document.pageAspectRatio(at: pageIndex),
        )
    }

    /// Decodes at the needed size. The size is checked again afterwards, because the first decode of a page is
    /// what reveals its aspect ratio.
    private func decodePage(targetMaxPixel: CGFloat) async -> UIImage? {
        guard let base = await document.loadPageImage(at: pageIndex, maxPixelDimension: targetMaxPixel),
              !Task.isCancelled else { return nil }
        let refined = targetMaxPixelDimension()
        guard refined > targetMaxPixel + 1 else { return base }
        if !needsProcessing {
            renderedImage = base
        }
        return await document.loadPageImage(at: pageIndex, maxPixelDimension: refined) ?? base
    }

    private func loadImage() async {
        guard !Task.isCancelled,
              document.pages.indices.contains(pageIndex),
              case .image = document.pages[pageIndex].content else { return }

        let targetMaxPixel = targetMaxPixelDimension()
        let cached = document.cachedPageImageStatus(at: pageIndex, targetMaxPixelDimension: targetMaxPixel)
        // A smaller cached bitmap is shown at once and replaced when the sharper one is ready.
        if !needsProcessing, let cached {
            renderedImage = cached.image
            if cached.satisfiesTarget {
                return
            }
        }

        let decoded: UIImage? = if let cached, cached.satisfiesTarget {
            cached.image
        } else {
            await decodePage(targetMaxPixel: targetMaxPixel)
        }
        guard let base = decoded, !Task.isCancelled else { return }

        guard needsProcessing else {
            renderedImage = base
            return
        }

        let crop = marginCropEnabled
        let adjustment = colorAdjustment
        let key = "\(document.url.lastPathComponent)-\(pageIndex)"
        // A detached task does not inherit cancellation, so it is forwarded: a cell that scrolled away stops early.
        let work = Task.detached(priority: .userInitiated) {
            var image = base
            try Task.checkCancellation()
            if crop {
                image = ImageProcessor.shared.cropMargins(of: image, cacheKey: key)
            }
            try Task.checkCancellation()
            if !adjustment.isDefault {
                image = ImageProcessor.shared.apply(adjustment: adjustment, to: image)
            }
            return image
        }
        let processed: UIImage? = await withTaskCancellationHandler {
            try? await work.value
        } onCancel: {
            work.cancel()
        }
        guard let processed, !Task.isCancelled else { return }
        renderedImage = processed
    }
}
