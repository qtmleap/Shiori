import ShioriCore
import SwiftUI
import UIKit

extension ReaderSlotViewController {
    // MARK: Pages

    func buildPages() {
        if isTextSlot {
            scrollView.isHidden = true
            pageStates = [PageState(pageIndex: slot.primaryPageIndex, isText: true)]
            installTextPageView()
            return
        }

        let pair = slot.visualPair(direction: configuration.direction)
        let visual: [Int] = [pair.left, pair.right].compactMap(\.self)
        for pageIndex in visual {
            let state = PageState(pageIndex: pageIndex, isText: false)
            if let cached = document.cachedBestPageImage(at: pageIndex) {
                state.image = cached
                if configuration.marginCropEnabled, let crop = cachedCrop(for: state, image: cached) {
                    state.crop = crop
                }
                state.isHiRes = cached.size.width > EPUBDocument.defaultPageMaxPixelDimension
                state.surface.setImage(cached, normalizedCrop: state.crop)
            }
            state.surface.apply(configuration.colorAdjustment)
            contentView.addSubview(state.surface)
            pageStates.append(state)
        }
        if configuration.marginCropEnabled {
            pageStates.forEach(requestCropIfNeeded(for:))
        }
    }

    func cropKey(for state: PageState) -> String {
        "\(document.url.lastPathComponent)-\(state.pageIndex)"
    }

    func cachedCrop(for state: PageState, image: UIImage? = nil) -> CGRect? {
        if let rect = ImageProcessor.cachedNormalizedContentRect(forKey: cropKey(for: state)) {
            return rect
        }
        if let image = image ?? state.image {
            return ImageProcessor.cachedNormalizedContentRect(for: image)
        }
        return nil
    }

    func requestCropIfNeeded(for state: PageState) {
        guard configuration.marginCropEnabled, !state.cropRequested, let image = state.image else { return }
        if cachedCrop(for: state, image: image) != nil {
            return
        }
        state.cropRequested = true
        let key = cropKey(for: state)
        Task.detached(priority: .userInitiated) { [weak self] in
            let rect = ImageProcessor.detectNormalizedContentRect(in: image, cacheKey: key)
            await MainActor.run { [weak self] in
                guard let self else { return }
                state.cropRequested = false
                guard configuration.marginCropEnabled, state.crop != rect else { return }
                state.crop = rect
                state.surface.setNormalizedCrop(rect)
                layoutPages()
            }
        }
    }

    func aspect(of state: PageState) -> CGFloat {
        if let image = state.image, image.size.width > 0, image.size.height > 0 {
            let width = image.size.width * state.crop.width
            let height = image.size.height * state.crop.height
            if width > 0, height > 0 {
                return width / height
            }
        }
        if let known = document.pageAspectRatio(at: state.pageIndex), known > 0.05 {
            return known
        }
        return 0.7
    }

    /// Lays out the zoomable container (aspect-fit) and the one or two page surfaces inside it.
    func layoutPages() {
        guard isViewLoaded, !pageStates.contains(where: \.isText) else { return }
        let bounds = view.bounds.size
        guard bounds.width > 0, bounds.height > 0, !pageStates.isEmpty else { return }

        if scrollView.zoomScale != 1 {
            scrollView.setZoomScale(1, animated: false)
        }
        let ratios = pageStates.map(aspect(of:))
        let total = max(ratios.reduce(0, +), 0.05)
        var height = bounds.height
        var width = height * total
        if width > bounds.width {
            width = bounds.width
            height = width / total
        }
        width = floor(width * 2) / 2
        height = floor(height * 2) / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView.transform = .identity
        contentView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        scrollView.contentSize = CGSize(width: width, height: height)
        var x: CGFloat = 0
        for (index, state) in pageStates.enumerated() {
            let pageWidth = index == pageStates.count - 1 ? width - x : (width * ratios[index] / total).rounded()
            state.surface.frame = CGRect(x: x, y: 0, width: pageWidth, height: height)
            x += pageWidth
        }
        if pageStates.count == 2 {
            let gutterWidth = max(8, width * 0.016)
            gutterLayer.frame = CGRect(
                x: pageStates[0].surface.frame.maxX - gutterWidth / 2,
                y: 0,
                width: gutterWidth,
                height: height,
            )
        }
        CATransaction.commit()
        centerContent()
    }

    func centerContent() {
        let content = scrollView.contentSize
        let bounds = scrollView.bounds.size
        let insetX = max(0, (bounds.width - content.width) / 2)
        let insetY = max(0, (bounds.height - content.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if scrollView.zoomScale <= 1.001 {
            scrollView.contentOffset = CGPoint(x: -insetX, y: -insetY)
        }
    }

    func refreshPlaceholders() {
        let status = ReaderSlotLoadStatus.resolve(
            pages: pageStates.map { .init(isText: $0.isText, hasImage: $0.image != nil, didFail: $0.didFail) },
        )
        if status == .loading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        loadErrorView.isHidden = status != .failed
        // The error text and its button replace the page for VoiceOver.
        scrollView.isAccessibilityElement = !isTextSlot && status != .failed
    }

    // MARK: Loading

    /// Starts (or promotes) decoding of the slot's pages. Neighbouring, not-yet-visible slots load at utility
    /// priority; the visible slot is promoted to user-initiated and joins any in-flight decode. Pages that failed wait
    /// for `retryFailedPages()`.
    func startLoading(foreground: Bool) {
        for state in pageStates where !state.isText && state.image == nil && !state.didFail {
            if let existing = loadTasks[state.pageIndex] {
                if existing.foreground || !foreground {
                    continue
                }
                existing.task.cancel()
            }
            let pageIndex = state.pageIndex
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                let maxPixel = EPUBDocument.defaultPageMaxPixelDimension
                var wasForeground = foreground
                var image = await self.loadPageImage(pageIndex, maxPixel, foreground)
                if image == nil, !Task.isCancelled, self.isVisible {
                    wasForeground = true
                    image = await self.loadPageImage(pageIndex, maxPixel, true)
                }
                // A cancelled task was replaced, so `loadTasks` already belongs to its successor.
                guard !Task.isCancelled else { return }
                if let image {
                    self.didLoad(image, pageIndex: pageIndex)
                } else {
                    self.didFailLoading(pageIndex: pageIndex, wasForeground: wasForeground)
                }
            }
            loadTasks[pageIndex] = (task, foreground)
        }
    }

    func cancelLoading() {
        loadTasks.values.forEach { $0.task.cancel() }
        loadTasks.removeAll()
        hiResTask?.cancel()
        hiResTask = nil
    }

    func didLoad(_ image: UIImage, pageIndex: Int) {
        loadTasks[pageIndex] = nil
        guard let state = pageStates.first(where: { $0.pageIndex == pageIndex }) else { return }
        let before = aspect(of: state)
        state.image = image
        state.didFail = false
        if configuration.marginCropEnabled, let crop = cachedCrop(for: state, image: image) {
            state.crop = crop
        }
        state.surface.setImage(image, normalizedCrop: state.crop)
        requestCropIfNeeded(for: state)
        if abs(aspect(of: state) - before) > 0.002 || lastLayoutSize == .zero {
            layoutPages()
        } else if state.surface.frame.isEmpty {
            layoutPages()
        }
        refreshPlaceholders()
    }

    /// A background decode also ends without an image when the prefetch plan it joined was replaced, so only a
    /// foreground attempt proves the page unreadable. Otherwise the page is decoded again once it becomes visible.
    func didFailLoading(pageIndex: Int, wasForeground: Bool) {
        loadTasks[pageIndex] = nil
        guard wasForeground,
              let state = pageStates.first(where: { $0.pageIndex == pageIndex }), state.image == nil else { return }
        state.didFail = true
        refreshPlaceholders()
    }

    @objc func retryFailedPages() {
        for state in pageStates {
            state.didFail = false
        }
        refreshPlaceholders()
        startLoading(foreground: true)
    }

    /// Swaps in a higher-resolution decode once the user has zoomed in, so text stays crisp at 3-4x.
    func loadHiResIfNeeded() {
        guard hiResTask == nil else { return }
        let base = EPUBDocument.defaultPageMaxPixelDimension
        let target = min(4096, base * 1.7)
        guard target > base + 64 else { return }
        let pending = pageStates.filter { !$0.isText && !$0.isHiRes && $0.image != nil }
        guard !pending.isEmpty else { return }
        hiResTask = Task { @MainActor [weak self] in
            for state in pending {
                guard let self, !Task.isCancelled else { return }
                let image = await document.loadPageImage(at: state.pageIndex, maxPixelDimension: target, isForeground: true)
                guard !Task.isCancelled, let image else { continue }
                state.isHiRes = true
                if let current = state.image?.cgImage, let new = image.cgImage, new.width > current.width {
                    state.image = image
                    state.surface.setImage(image, normalizedCrop: state.crop)
                }
            }
            self?.hiResTask = nil
        }
    }
}
