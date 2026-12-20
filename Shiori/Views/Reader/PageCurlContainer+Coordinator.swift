import ShioriCore
import SwiftUI
import UIKit

extension PageCurlContainer {
    // MARK: Coordinator

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
        UIGestureRecognizerDelegate
    {
        var parent: PageCurlContainer
        weak var pageViewController: UIPageViewController?
        private var dismissPanGesture: UIPanGestureRecognizer?
        var displayedSlotIndex: Int = 0
        var lastSlotsRevision: Int = -1
        var lastSlotCount: Int = -1
        var lastDirection: ReadingDirection = .rtl
        var lastDocumentID: ObjectIdentifier?
        var lastConfiguration: ReaderSlotConfiguration?

        /// LRU of live slot controllers keyed by slot index (front = most recently used).
        private var cache: [Int: ReaderSlotViewController] = [:]
        private var lruOrder: [Int] = []
        private let cacheRadius = 3

        var document: EPUBDocument { parent.document }

        init(parent: PageCurlContainer) {
            self.parent = parent
        }

        func installDismissGesture(on pvc: UIPageViewController) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pvc.view.addGestureRecognizer(pan)
            dismissPanGesture = pan
        }

        // MARK: Swipe-down to dismiss

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === dismissPanGesture,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pageViewController?.view
            else {
                return true
            }
            guard parent.canSwipeDownToDismiss, parent.onSwipeDownDismiss != nil, let current = currentController(),
                  current.canBeginSwipeDownDismiss else { return false }
            let velocity = pan.velocity(in: view)
            // Require a clearly downward vertical swipe so horizontal page turns never get intercepted.
            return velocity.y > 40 && velocity.y > abs(velocity.x) * 1.5
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer,
        ) -> Bool {
            gestureRecognizer === dismissPanGesture && otherGestureRecognizer is UIPanGestureRecognizer
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer,
        ) -> Bool {
            false
        }

        @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
            guard let view = pageViewController?.view else { return }
            let dy = max(0, gesture.translation(in: view).y)
            let vy = gesture.velocity(in: view).y

            switch gesture.state {
                case .began, .changed:
                    let progress = min(dy / 280.0, 1.0)
                    let scale = 1.0 - progress * 0.12
                    view.transform = CGAffineTransform(translationX: 0, y: dy).scaledBy(x: scale, y: scale)
                    view.layer.cornerRadius = progress * 28
                    view.layer.masksToBounds = dy > 0
                case .ended:
                    if dy > 100 || vy > 750 {
                        parent.onSwipeDownDismiss?()
                    } else {
                        resetDismissTransform(on: view)
                    }
                case .cancelled, .failed:
                    resetDismissTransform(on: view)
                default:
                    break
            }
        }

        private func resetDismissTransform(on view: UIView) {
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState],
            ) {
                view.transform = .identity
                view.layer.cornerRadius = 0
            } completion: { _ in
                view.layer.masksToBounds = false
            }
        }

        func makeConfiguration() -> ReaderSlotConfiguration {
            ReaderSlotConfiguration(
                direction: parent.direction,
                darkBackground: parent.darkBackground,
                marginCropEnabled: parent.marginCropEnabled,
                colorAdjustment: parent.colorAdjustment,
                tapZonesEnabled: parent.tapZonesEnabled,
                interactionMode: parent.interactionMode,
            )
        }

        // MARK: Cache

        func invalidateCache() {
            for controller in cache.values { controller.cancelLoading() }
            cache.removeAll()
            lruOrder.removeAll()
        }

        private func touch(_ index: Int) {
            if let position = lruOrder.firstIndex(of: index) { lruOrder.remove(at: position) }
            lruOrder.insert(index, at: 0)
        }

        private func evict(keeping center: Int) {
            let maxCount = cacheRadius * 2 + 3
            while lruOrder.count > maxCount {
                // Evict the cached slot farthest from the page the user is looking at.
                guard let victim = lruOrder.max(by: { abs($0 - center) < abs($1 - center) }) else { break }
                if let controller = cache[victim], controller.parent == nil {
                    controller.cancelLoading()
                    cache[victim] = nil
                    lruOrder.removeAll { $0 == victim }
                } else {
                    break
                }
            }
        }

        func viewController(forSlotIndex index: Int) -> ReaderSlotViewController? {
            guard parent.slots.indices.contains(index) else { return nil }
            if let cached = cache[index] {
                touch(index)
                return cached
            }
            let controller = ReaderSlotViewController(
                slotIndex: index,
                slot: parent.slots[index],
                document: parent.document,
                configuration: makeConfiguration(),
            )
            wire(controller)
            cache[index] = controller
            touch(index)
            evict(keeping: displayedSlotIndex)
            return controller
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

        /// Builds the neighbouring slot controllers ahead of the swipe (their pages decode at utility priority)
        /// and tells the document which pages to keep prefetched.
        func warmNeighbours(of index: Int) {
            guard !parent.slots.isEmpty else { return }
            var prefetchOrder: [Int] = []
            let forward = parent.slots.indices.contains(index + 1) ? [index + 1] : []
            let backward = parent.slots.indices.contains(index - 1) ? [index - 1] : []
            // Reading order first (next slot), then the previous one, then one further ahead.
            var order = forward + backward
            if parent.slots.indices.contains(index + 2) { order.append(index + 2) }
            if parent.slots.indices.contains(index - 2) { order.append(index - 2) }
            for neighbour in order {
                guard let controller = viewController(forSlotIndex: neighbour) else { continue }
                controller.loadViewIfNeeded()
                prefetchOrder.append(contentsOf: parent.slots[neighbour].pageIndices)
            }
            if let current = cache[index] {
                current.startLoading(foreground: true)
            }
            let currentPages = parent.slots.indices.contains(index) ? parent.slots[index].pageIndices : []
            parent.document.prefetchPages(currentPages + prefetchOrder)
        }

        func applyConfigurationToLiveControllers(_ configuration: ReaderSlotConfiguration) {
            // Visible controller first so the slider feels instant, neighbours after.
            if let visible = cache[displayedSlotIndex] { visible.configure(configuration) }
            for (index, controller) in cache where index != displayedSlotIndex {
                controller.configure(configuration)
            }
        }

        func currentController() -> ReaderSlotViewController? {
            (pageViewController?.viewControllers?.first as? ReaderSlotViewController) ?? cache[displayedSlotIndex]
        }

        // MARK: UIPageViewControllerDataSource

        /// UIKit calls "Before" when swiping left-to-right (towards visual left).
        /// In RTL manga, visual left = NEXT page (+1). In LTR, visual left = PREVIOUS page (-1).
        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController,
        ) -> UIViewController? {
            guard let slotVC = viewController as? ReaderSlotViewController else { return nil }
            let target = (parent.direction == .rtl) ? (slotVC.slotIndex + 1) : (slotVC.slotIndex - 1)
            return self.viewController(forSlotIndex: target)
        }

        /// UIKit calls "After" when swiping right-to-left (towards visual right).
        /// In RTL manga, visual right = PREVIOUS page (-1). In LTR, visual right = NEXT page (+1).
        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController,
        ) -> UIViewController? {
            guard let slotVC = viewController as? ReaderSlotViewController else { return nil }
            let target = (parent.direction == .rtl) ? (slotVC.slotIndex - 1) : (slotVC.slotIndex + 1)
            return self.viewController(forSlotIndex: target)
        }

        // MARK: UIPageViewControllerDelegate

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController],
        ) {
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
            guard completed,
                  let current = pageViewController.viewControllers?.first as? ReaderSlotViewController
            else {
                return
            }
            displayedSlotIndex = current.slotIndex
            touch(current.slotIndex)
            parent.onZoomStateChanged?(false)
            if parent.currentSlotIndex != current.slotIndex {
                let newIndex = current.slotIndex
                DispatchQueue.main.async { [weak self] in
                    self?.parent.currentSlotIndex = newIndex
                    self?.parent.onSlotChanged?(newIndex)
                }
            }
            warmNeighbours(of: current.slotIndex)
        }
    }
}
