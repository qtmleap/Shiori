import ShioriCore
import UIKit

extension PageCurlContainer.Coordinator {
    /// Everything that decides where a chapter's page breaks fall.
    struct TextLayoutKey: Equatable {
        let style: TextReadingStyle
        let metrics: TextPageMetrics
    }

    // MARK: Pages & directions

    /// Vertical writing reads right to left and horizontal writing left to right, whatever the book's page direction.
    func direction(ofSlot index: Int) -> ReadingDirection {
        isTextSlot(index) ? parent.textStyle.pageDirection : parent.direction
    }

    /// `nil` from a chapter that is still paginating: its neighbours are unknown.
    func page(_ page: ReaderPageAddress, steppedBy delta: Int) -> ReaderPageAddress? {
        guard !isPaginationPending(page.slotIndex) else { return nil }
        return ReaderPageStepper.step(
            from: page,
            by: delta,
            slotCount: parent.slots.count,
            subPageCount: { textLayout(forSlot: $0)?.pageCount ?? 1 },
        )
    }

    /// The page of `slot` holding the stored reading position (the first page when there is none).
    func restoredPage(inSlot index: Int) -> ReaderPageAddress {
        guard let layout = textLayout(forSlot: index) else {
            return ReaderPageAddress(slotIndex: index, subPageIndex: 0)
        }
        let progress = progressStore.progress(forPage: parent.slots[index].primaryPageIndex) ?? 0
        return ReaderPageAddress(slotIndex: index, subPageIndex: layout.pageIndex(forProgress: progress))
    }

    /// Call for page turns and jumps only: re-storing after a reflow would creep towards the chapter start.
    /// Pass `progress` when the position is known more precisely than the start of `page`.
    func recordProgress(at page: ReaderPageAddress, progress: Double? = nil) {
        guard let layout = textLayout(forSlot: page.slotIndex) else { return }
        progressStore.setProgress(
            progress ?? layout.progress(forPageIndex: page.subPageIndex),
            isAtEnd: page.subPageIndex >= max(0, layout.pageCount - 1),
            forPage: parent.slots[page.slotIndex].primaryPageIndex,
        )
    }

    /// Re-evaluates only the end flag of the visible chapter: after the first layout or a reflow the stored position
    /// must stay as it is, but a one-page chapter has to report its end without any page turn.
    func refreshDisplayedEndState() {
        guard let layout = textLayout(forSlot: displayedSlotIndex) else { return }
        progressStore.setIsAtEnd(
            displayedPage.subPageIndex >= max(0, layout.pageCount - 1),
            forPage: parent.slots[displayedSlotIndex].primaryPageIndex,
        )
    }

    func currentTextPosition() -> TextPositionSnapshot? {
        guard !awaitsViewport, let layout = textLayout(forSlot: displayedSlotIndex) else { return nil }
        let pageIndex = parent.slots[displayedSlotIndex].primaryPageIndex
        return TextPositionSnapshot(
            pageIndex: pageIndex,
            subPageIndex: displayedPage.subPageIndex,
            subPageCount: layout.pageCount,
            // The stored value is at least as precise as the start of the page on screen.
            progress: progressStore.progress(forPage: pageIndex)
                ?? layout.progress(forPageIndex: displayedPage.subPageIndex),
        )
    }

    // MARK: First page

    /// Presents the slot SwiftUI asks for. A text chapter opened before the page view is in a window is paginated
    /// by `updateViewport` instead: its safe area is unknown until then.
    func openFirstPage() {
        let slot = min(max(parent.currentSlotIndex, 0), max(0, parent.slots.count - 1))
        displayedPage = ReaderPageAddress(slotIndex: slot, subPageIndex: 0)
        awaitsViewport = pageViewController?.view.window == nil && isTextSlot(slot)
        if !awaitsViewport {
            presentFirstPage()
        }
    }

    private func presentFirstPage() {
        navigationToken += 1
        displayedPage = restoredPage(inSlot: displayedSlotIndex)
        refreshDisplayedEndState()
        guard let initial = viewController(for: displayedPage) else { return }
        pageViewController?.setViewControllers([initial], direction: .forward, animated: false)
        ensureDisplayedPagination()
        setNeedsWarmUp()
    }

    // MARK: Reflow

    /// Reads the real page area once the container is on screen (until then the seeded size is used).
    func viewportDidChange() {
        guard let view = pageViewController?.view, let window = view.window else { return }
        // The swipe-down transform moves the page through its own safe area; the window's insets stay put.
        let fillsWindow = view.bounds.size == window.bounds.size
        updateViewport(size: view.bounds.size, insets: fillsWindow ? window.safeAreaInsets : view.safeAreaInsets)
    }

    func updateViewport(size: CGSize, insets: UIEdgeInsets) {
        guard size.width > 0, size.height > 0 else { return }
        viewportSize = size
        viewportInsets = insets
        guard awaitsViewport else { return reflowTextIfNeeded() }
        awaitsViewport = false
        // SwiftUI may have moved on since the container was made.
        let slot = min(max(parent.currentSlotIndex, 0), max(0, parent.slots.count - 1))
        displayedPage = ReaderPageAddress(slotIndex: slot, subPageIndex: 0)
        updateTextLayoutKey()
        presentFirstPage()
        // Laying out during a presentation can make `UIPageViewController` drop the page.
        setNeedsPresentationCheck()
    }

    /// Records the current page-break inputs. Returns `true` when they changed, which makes older text pages stale.
    @discardableResult
    func updateTextLayoutKey() -> Bool {
        let style = parent.textStyle
        let metrics = TextPageMetrics.make(
            viewportSize: viewportSize, safeAreaInsets: viewportInsets, style: style, options: parent.textLayoutOptions,
        )
        let key = TextLayoutKey(style: style, metrics: metrics)
        guard key != textLayoutKey else { return false }
        textLayoutKey = key
        resetPagination()
        textGeneration += 1
        return true
    }

    /// Rotation, resize or typography change: keeps the reading position, drops every stale page.
    ///
    /// The visible controller is updated in place, because `UIPageViewController` can ignore `setViewControllers`
    /// during a rotation. Until the new page breaks are known it keeps showing its old page.
    func reflowTextIfNeeded() {
        guard updateTextLayoutKey() else { return }
        navigationToken += 1
        let visible = cache[displayedPage]
        for (page, controller) in cache where controller.isTextSlot {
            removeFromCache(page)
        }
        if let layout = textLayout(forSlot: displayedSlotIndex) {
            displayedPage = restoredPage(inSlot: displayedSlotIndex)
            if let visible {
                visible.showTextPage(displayedPage.subPageIndex, of: layout, generation: textGeneration)
                store(visible)
            }
        } else if let visible, visible.isTextSlot {
            store(visible)
        }
        refreshDisplayedEndState()
        ensureDisplayedPagination()
        setNeedsNeighbourReload()
        setNeedsWarmUp()
    }

    // MARK: Jump requests

    /// An explicit jump, possibly to another position of the chapter already on screen.
    func jump(_ request: ReaderJumpRequest) {
        guard lastJumpRequestID != request.id,
              let index = parent.slots.firstIndex(where: { $0.pageIndices.contains(request.pageIndex) })
        else { return }
        lastJumpRequestID = request.id
        let progress = isTextSlot(index) ? request.chapterProgress ?? 0 : nil
        let isSameSlot = index == displayedSlotIndex
        if awaitsViewport {
            if let progress {
                progressStore.setProgress(progress, forPage: request.pageIndex)
            }
        } else if !isSameSlot || progress != nil {
            jump(toSlot: index, progress: progress)
        }
        if parent.currentSlotIndex != index {
            writeSlotIndex(index)
        } else if isSameSlot, progress != nil, !awaitsViewport {
            parent.onTextPageTurned?()
        }
    }
}
