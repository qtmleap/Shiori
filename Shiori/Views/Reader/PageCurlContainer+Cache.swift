import ShioriCore
import UIKit

extension PageCurlContainer.Coordinator {
    private static let maxCachedControllers = 9

    // MARK: Slot controllers

    func invalidateCache() {
        for controller in cache.values {
            controller.cancelLoading()
        }
        cache.removeAll()
        lruOrder.removeAll()
        resetPagination()
        clearPendingIntents()
    }

    /// Controller for `page`, reused from the cache when possible.
    ///
    /// Pass `source` when UIKit asks for a swipe neighbour. Where the reading direction flips (an image slot next to a
    /// text chapter) the same page can be the neighbour on both sides of `source`, and the scrolling page view
    /// controller throws when it is handed one controller twice. Such neighbours are therefore always new instances;
    /// `adopt(_:)` caches the one that actually ends up on screen.
    func viewController(
        for page: ReaderPageAddress,
        neighbourOf source: ReaderPageAddress? = nil,
    ) -> ReaderSlotViewController? {
        guard parent.slots.indices.contains(page.slotIndex) else { return nil }
        let isShareable = source.map { direction(ofSlot: $0.slotIndex) == direction(ofSlot: page.slotIndex) } ?? true
        if isShareable, let cached = cache[page] {
            touch(page)
            if cached.isTextSlot, cached.textLayout == nil, let layout = textLayout(forSlot: page.slotIndex) {
                cached.showTextPage(page.subPageIndex, of: layout, generation: textGeneration)
            }
            return cached
        }
        let layout = textLayout(forSlot: page.slotIndex)
        // A pending chapter shows a placeholder, whose page count is unknown.
        let isPending = layout == nil && isTextSlot(page.slotIndex)
        guard page.subPageIndex >= 0, isPending || page.subPageIndex < (layout?.pageCount ?? 1) else { return nil }
        let controller = ReaderSlotViewController(
            slotIndex: page.slotIndex,
            slot: parent.slots[page.slotIndex],
            document: parent.document,
            configuration: makeConfiguration(),
        )
        if let layout {
            controller.showTextPage(page.subPageIndex, of: layout, generation: textGeneration)
        }
        wire(controller)
        if isShareable {
            store(controller)
        } else {
            uncachedNeighbours.add(controller)
        }
        return controller
    }

    func store(_ controller: ReaderSlotViewController) {
        cache[controller.page] = controller
        touch(controller.page)
        evictUnused()
    }

    func removeFromCache(_ page: ReaderPageAddress) {
        cache[page] = nil
        lruOrder.removeAll { $0 == page }
    }

    private func touch(_ page: ReaderPageAddress) {
        lruOrder.removeAll { $0 == page }
        lruOrder.insert(page, at: 0)
    }

    /// Drops the least recently used controllers that are neither on screen nor held by the page view controller.
    private func evictUnused() {
        while lruOrder.count > Self.maxCachedControllers {
            let victim = lruOrder.dropFirst().last { $0 != displayedPage && cache[$0]?.parent == nil }
            guard let victim else { return }
            cache[victim]?.cancelLoading()
            removeFromCache(victim)
        }
    }

    private func wire(_ controller: ReaderSlotViewController) {
        controller.onTapAction = { [weak self] action in self?.parent.onTapAction(action) }
        controller.onLongPressChanged = { [weak self] point, size, image in
            self?.parent.onLongPressChanged?(point, size, image)
        }
        controller.onLongPressEnded = { [weak self] in self?.parent.onLongPressEnded?() }
        controller.onZoomStateChanged = { [weak self] index, zoomed in
            guard let self, index == displayedSlotIndex || !zoomed else { return }
            parent.onZoomStateChanged?(zoomed)
        }
    }

    /// Builds the neighbouring pages ahead of the next turn (images decode at utility priority, chapters paginate
    /// off the main thread) and tells the document which pages to keep prefetched.
    func warmNeighbours() {
        guard !parent.slots.isEmpty else { return }
        ensureDisplayedPagination()
        for index in [displayedSlotIndex + 1, displayedSlotIndex - 1] {
            requestPagination(forSlot: index, priority: .utility)
        }
        // Reading order first, then the previous page, then one further on each side.
        let next = page(displayedPage, steppedBy: 1)
        let previous = page(displayedPage, steppedBy: -1)
        let further = [next.flatMap { page($0, steppedBy: 1) }, previous.flatMap { page($0, steppedBy: -1) }]
        for neighbour in ([next, previous] + further).compactMap(\.self)
            where !isPaginationPending(neighbour.slotIndex)
        {
            viewController(for: neighbour)?.loadViewIfNeeded()
        }
        cache[displayedPage]?.startLoading(foreground: true)

        let slot = displayedSlotIndex
        let prefetchOrder = [slot, slot + 1, slot - 1, slot + 2, slot - 2].filter(parent.slots.indices.contains)
        parent.document.prefetchPages(prefetchOrder.flatMap { parent.slots[$0].pageIndices })
    }

    /// Warms up after the current layout pass, so chapters are paginated once, at their final size.
    func setNeedsWarmUp() {
        guard !warmUpPending else { return }
        warmUpPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, warmUpPending else { return }
            warmUpPending = false
            // A running page turn warms its own neighbours when it finishes.
            if !isTransitioning {
                warmNeighbours()
            }
        }
    }

    func applyConfigurationToLiveControllers(_ configuration: ReaderSlotConfiguration) {
        // Visible controller first so the slider feels instant, neighbours after.
        cache[displayedPage]?.configure(configuration)
        for (page, controller) in cache where page != displayedPage {
            controller.configure(configuration)
        }
        for controller in uncachedNeighbours.allObjects {
            controller.configure(configuration)
        }
    }

    func currentController() -> ReaderSlotViewController? {
        (pageViewController?.viewControllers?.first as? ReaderSlotViewController) ?? cache[displayedPage]
    }
}
