import ShioriCore
import UIKit

extension PageCurlContainer.Coordinator {
    // MARK: Page turns

    /// Turns one page in reading order, inside a text chapter or across slots, with the native transition. Steps
    /// taken while a chapter is still paginating are kept until its page count is known.
    func step(by delta: Int) {
        guard !awaitsViewport else { return }
        queuedSteps += delta
        if !isTransitioning {
            playQueuedSteps()
        }
    }

    private func turn(to target: ReaderPageAddress, forward: Bool) {
        let direction = navigationDirection(forward: forward, fromSlot: displayedSlotIndex)
        supersedeTransition()
        settle(on: target)
        showDisplayedPage(direction: direction, animated: true)
        ensureDisplayedPagination()
    }

    /// A slot chosen from outside (contents, slider, thumbnails, bookmark) opens at its first page, or at
    /// `progress` inside its chapter.
    func jump(toSlot index: Int, progress: Double? = nil) {
        let source = displayedSlotIndex
        queuedSteps = 0
        supersedeTransition()
        clearPendingIntents()
        navigationToken += 1
        let layout = textLayout(forSlot: index)
        let subPage = progress.flatMap { layout?.pageIndex(forProgress: $0) } ?? 0
        let forward = index == source ? subPage > displayedPage.subPageIndex : index > source
        let direction = navigationDirection(forward: forward, fromSlot: source)
        // Never stack an animated change on a running one: the scrolling style can throw. Only a slide has to look
        // like it travels to the neighbouring page; a cross-fade suits any distance.
        let animated = (abs(index - source) == 1 || parent.transitionStyle == .fade) && !isTransitioning
        moveCursor(to: ReaderPageAddress(slotIndex: index, subPageIndex: subPage))
        pendingAnchorAtEndSlots.remove(index)
        if layout != nil {
            recordProgress(at: displayedPage, progress: progress)
        } else if isTextSlot(index) {
            pendingJumpProgress[index] = progress ?? 0
            deferProgress(forSlot: index, progress: progress)
        }
        showDisplayedPage(direction: direction, animated: animated)
        ensureDisplayedPagination()
    }

    /// The slot list was rebuilt: shows `index` again at its stored reading position.
    func reload(atSlot index: Int) {
        queuedSteps = 0
        supersedeTransition()
        resetPagination()
        clearPendingIntents()
        navigationToken += 1
        guard parent.slots.indices.contains(index) else { return }
        displayedPage = restoredPage(inSlot: index)
        neighbourReloadPending = true
        showDisplayedPage(direction: .forward, animated: false)
        // UIPageViewController (.pageCurl) can silently ignore setViewControllers called during a SwiftUI rotation
        // layout pass even when transitionCoordinator is nil; verify on the next turn.
        setNeedsPresentationCheck()
        ensureDisplayedPagination()
    }

    /// Presents `displayedPage` again on the next main-queue turn if UIKit ended up showing something else.
    func setNeedsPresentationCheck() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !isTransitioning,
                  let expected = viewController(for: displayedPage),
                  pageViewController?.viewControllers?.first !== expected else { return }
            applyDisplayedPage(direction: .forward, animated: false)
        }
    }

    /// In RTL, advancing turns from left to right (`.reverse` in UIKit's LTR coordinates).
    private func navigationDirection(
        forward: Bool,
        fromSlot index: Int,
    ) -> UIPageViewController.NavigationDirection {
        forward == (direction(ofSlot: index) == .rtl) ? .reverse : .forward
    }

    private func moveCursor(to target: ReaderPageAddress) {
        let source = displayedPage
        displayedPage = target
        guard target != source else { return }
        // Turning back into a chapter that is still paginating lands on its last page once that is known.
        if target.slotIndex < source.slotIndex, isPaginationPending(target.slotIndex) {
            pendingAnchorAtEndSlots.insert(target.slotIndex)
        }
        // UIKit keeps the page just left as the neighbour on the side it came from. That is wrong when the reading
        // direction flips or when the move skipped pages.
        let isAdjacent = page(target, steppedBy: 1) == source || page(target, steppedBy: -1) == source
        let flips = direction(ofSlot: source.slotIndex) != direction(ofSlot: target.slotIndex)
        if !isAdjacent || flips {
            neighbourReloadPending = true
        }
        // UIKit may still hold the cached instance on the wrong side; present a new one instead.
        if flips {
            removeFromCache(target)
        }
    }

    /// The reader turned to `target`: remembers the position (`progress`, or the start of the page) and tells SwiftUI.
    private func settle(on target: ReaderPageAddress, progress: Double? = nil) {
        let moved = target != displayedPage
        navigationToken += 1
        moveCursor(to: target)
        if isPaginationPending(target.slotIndex) {
            if let progress {
                pendingJumpProgress[target.slotIndex] = progress
            }
            deferProgress(forSlot: target.slotIndex, progress: progress)
        } else {
            recordProgress(at: target, progress: progress)
        }
        if parent.currentSlotIndex != target.slotIndex {
            writeSlotIndex(target.slotIndex)
            parent.onSlotChanged?(target.slotIndex)
        } else if moved {
            parent.onTextPageTurned?()
        }
    }

    /// Records the position once the chapter has pages. The character position is written at once when it is already
    /// known (anything but turning back to the end).
    private func deferProgress(forSlot index: Int, progress: Double?) {
        pendingRecordSlots.insert(index)
        guard !pendingAnchorAtEndSlots.contains(index) else { return }
        progressStore.setProgress(progress ?? 0, forPage: parent.slots[index].primaryPageIndex)
    }

    // MARK: Presenting

    func showDisplayedPage(direction: UIPageViewController.NavigationDirection, animated: Bool) {
        guard let pageViewController else { return }
        if let transitionCoordinator = activeTransitionCoordinator(from: pageViewController) {
            // UIKit can silently drop setViewControllers during an active rotation transition; re-apply afterwards.
            transitionCoordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.applyDisplayedPage(direction: direction, animated: animated)
            }
        } else {
            applyDisplayedPage(direction: direction, animated: animated)
        }
    }

    private func applyDisplayedPage(direction: UIPageViewController.NavigationDirection, animated: Bool) {
        guard let pageViewController, let controller = viewController(for: displayedPage) else { return }
        let token = beginTransition()
        // A fade swaps pages without scrolling, so nothing UIKit loaded for an earlier swipe may be reused.
        if parent.transitionStyle == .fade {
            neighbourReloadPending = true
        }
        let completion: (Bool) -> Void = { [weak self] _ in
            // A newer transition owns the state when this one was interrupted.
            guard let self, token == transitionToken else { return }
            finishTransition()
        }
        switch pageTurnAnimation(animated: animated && pageViewController.view.window != nil) {
            case .none:
                pageViewController.setViewControllers([controller], direction: direction, animated: false)
                finishTransition()
            case .native:
                pageViewController.setViewControllers(
                    [controller], direction: direction, animated: true, completion: completion,
                )
            case .crossDissolve:
                crossDissolve(to: controller, in: pageViewController, direction: direction, completion: completion)
        }
    }

    /// How a page change that is not a swipe is shown.
    enum PageTurnAnimation {
        case none, native, crossDissolve
    }

    func pageTurnAnimation(animated: Bool) -> PageTurnAnimation {
        guard animated else { return .none }
        guard parent.transitionStyle == .fade else { return .native }
        return isReduceMotionEnabled() ? .none : .crossDissolve
    }

    private func crossDissolve(
        to controller: UIViewController,
        in pageViewController: UIPageViewController,
        direction: UIPageViewController.NavigationDirection,
        completion: @escaping (Bool) -> Void,
    ) {
        UIView.transition(
            with: pageViewController.view,
            duration: 0.22,
            options: [.transitionCrossDissolve, .allowUserInteraction],
            animations: {
                // The new page has to be in place at once; only the dissolve is animated.
                UIView.performWithoutAnimation {
                    pageViewController.setViewControllers([controller], direction: direction, animated: false)
                    pageViewController.view.layoutIfNeeded()
                }
            },
            completion: completion,
        )
    }

    private func activeTransitionCoordinator(from vc: UIViewController) -> UIViewControllerTransitionCoordinator? {
        var cursor: UIViewController? = vc
        while let current = cursor {
            if let coordinator = current.transitionCoordinator {
                return coordinator
            }
            cursor = current.parent
        }
        return vc.view.window?.rootViewController?.transitionCoordinator
    }

    // MARK: Transition state

    /// Bounded once the finger is up, so a completion UIKit never delivers cannot block page turns.
    var isTransitioning: Bool {
        guard let transitionStart else { return false }
        return isSwiping || CACurrentMediaTime() - transitionStart < 1.5
    }

    private var isSwiping: Bool {
        guard let pageViewController else { return false }
        if pageViewController.transitionStyle == .pageCurl {
            return pageViewController.gestureRecognizers.contains { $0.state == .began || $0.state == .changed }
        }
        return pageViewController.view.subviews.contains {
            guard let scroll = $0 as? UIScrollView else { return false }
            return scroll.isDragging || scroll.isDecelerating
        }
    }

    @discardableResult
    func beginTransition() -> Int {
        transitionToken += 1
        transitionStart = CACurrentMediaTime()
        return transitionToken
    }

    /// The cursor is about to move for another reason: completions of anything still running are stale from here on.
    /// Needed ahead of `beginTransition()`, which a rotation can defer.
    private func supersedeTransition() {
        transitionToken += 1
    }

    private func finishTransition() {
        transitionStart = nil
        guard queuedSteps == 0 || isPaginationPending(displayedSlotIndex) else {
            // The scrolling style can throw when a new animated turn starts inside the previous one's completion.
            DispatchQueue.main.async { [weak self] in
                guard let self, !isTransitioning, !playQueuedSteps() else { return }
                finishTransition()
            }
            return
        }
        warmNeighbours()
        if neighbourReloadPending {
            setNeedsNeighbourReload()
        }
    }

    /// Plays the requested steps in a single turn (several when taps came in during the last one). Steps beyond a
    /// chapter that is still paginating stay queued. Returns `false` when nothing moved.
    @discardableResult
    func playQueuedSteps() -> Bool {
        guard !isPaginationPending(displayedSlotIndex) else {
            ensureDisplayedPagination()
            return false
        }
        var remaining = queuedSteps
        let forward = remaining > 0
        var target = displayedPage
        while remaining != 0 {
            guard let next = page(target, steppedBy: remaining.signum()) else {
                // Either end of the book (a pending chapter is handled below).
                remaining = 0
                break
            }
            target = next
            remaining -= remaining.signum()
            if isPaginationPending(target.slotIndex) {
                break
            }
        }
        queuedSteps = remaining
        guard target != displayedPage else { return false }
        turn(to: target, forward: forward)
        return true
    }

    /// Makes UIKit ask for both neighbours again. Only the scrolling style keeps them; a curl asks on every swipe.
    func setNeedsNeighbourReload() {
        neighbourReloadPending = pageViewController?.transitionStyle == .scroll
        guard neighbourReloadPending else { return }
        DispatchQueue.main.async { [weak self] in
            // Still pending while a page turn runs; its end asks again.
            guard let self, neighbourReloadPending, !isTransitioning, !isSwiping, let pageViewController else { return }
            neighbourReloadPending = false
            pageViewController.dataSource = nil
            pageViewController.dataSource = self
        }
    }

    // MARK: UIPageViewControllerDataSource

    /// UIKit calls "Before" when swiping left-to-right (towards visual left).
    /// Reading right to left, visual left = NEXT page (+1). Left to right, visual left = PREVIOUS page (-1).
    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController,
    ) -> UIViewController? {
        neighbour(of: viewController, deltaInRTL: 1)
    }

    /// UIKit calls "After" when swiping right-to-left (towards visual right); the mirror image of "Before".
    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController,
    ) -> UIViewController? {
        neighbour(of: viewController, deltaInRTL: -1)
    }

    private func neighbour(of viewController: UIViewController, deltaInRTL: Int) -> UIViewController? {
        guard let controller = viewController as? ReaderSlotViewController,
              !controller.isTextSlot || controller.textLayout != nil else { return nil }
        let source = controller.page
        let delta = direction(ofSlot: source.slotIndex) == .rtl ? deltaInRTL : -deltaInRTL
        return page(source, steppedBy: delta).flatMap { self.viewController(for: $0, neighbourOf: source) }
    }

    // MARK: UIPageViewControllerDelegate

    func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController],
    ) {
        swipeToken = beginTransition()
        // Promote the page we are turning to so its decode jumps ahead of prefetch work.
        for case let pending as ReaderSlotViewController in pendingViewControllers {
            pending.startLoading(foreground: true)
        }
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool,
    ) {
        guard swipeToken == transitionToken else {
            // A jump, tap or slot rebuild took over during the swipe and owns the cursor and transition state. UIKit may
            // still have put the swiped page on screen.
            setNeedsPresentationCheck()
            if neighbourReloadPending {
                setNeedsNeighbourReload()
            }
            return
        }
        if completed, let current = pageViewController.viewControllers?.first as? ReaderSlotViewController {
            adopt(current)
            parent.onZoomStateChanged?(false)
        }
        finishTransition()
    }

    /// A swipe landed on `controller`: it becomes the cached instance for its page and the cursor follows it.
    private func adopt(_ controller: ReaderSlotViewController) {
        var progress: Double?
        let layout = controller.isTextSlot ? textLayout(forSlot: controller.slotIndex) : nil
        if controller.isTextSlot, let shown = controller.textLayout, controller.textGeneration != textGeneration {
            // The chapter was reflowed while the swipe was under way: keep the text the reader turned to. Its original
            // position is stored too, since the start of the new page can lie before it.
            progress = shown.progress(forPageIndex: controller.textPageIndex)
            if let layout {
                controller.showTextPage(
                    layout.pageIndex(forProgress: progress ?? 0), of: layout, generation: textGeneration,
                )
            }
        } else if let layout, controller.textLayout == nil {
            // A placeholder whose chapter paginated during the swipe.
            let subPage = controller.slotIndex < displayedSlotIndex ? layout.pageCount - 1 : 0
            controller.showTextPage(subPage, of: layout, generation: textGeneration)
        }
        controller.configure(lastConfiguration ?? makeConfiguration())
        settle(on: controller.page, progress: progress)
        store(controller)
        ensureDisplayedPagination()
    }
}
