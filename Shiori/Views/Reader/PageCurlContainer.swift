import ShioriCore
import SwiftUI
import UIKit

/// UIPageViewController-backed manga page container (page-curl or slide) with RTL/LTR support.
///
/// Every slot is a pure-UIKit `ReaderSlotViewController` (zoomable scroll view, 1-2 image views, GPU colour
/// overlays, zero-copy margin crop). Slot controllers are kept in a small LRU cache and reused across page turns.
///
/// Change-tracking tokens (all cheap `Int`/`Equatable` compares, nothing is allocated per SwiftUI update):
/// - `slotsRevision`: bump whenever the `slots` array content changes (wide-page detection, double-page toggle,
///   cover / shift settings...). Slot controllers are rebuilt only when this or `direction` changes.
/// - `colorAdjustment`, `marginCropEnabled`, `darkBackground`, `tapZonesEnabled`, `interactionMode` are applied
///   in place to the visible controller and the cached neighbours (no rebuild, no bitmap work).
struct PageCurlContainer: UIViewControllerRepresentable {
    let document: EPUBDocument
    let slots: [SpreadSlot]
    let slotsRevision: Int
    @Binding var currentSlotIndex: Int
    let direction: ReadingDirection
    let transitionStyle: PageTransitionStyle
    let darkBackground: Bool
    var hidesSystemBars: Bool = true
    var canSwipeDownToDismiss: Bool = true
    let marginCropEnabled: Bool
    let colorAdjustment: ColorAdjustment
    let tapZonesEnabled: Bool
    let interactionMode: ReaderInteractionMode
    /// Left / centre / right (and Kindle-style) tap zones resolved to a reader action.
    let onTapAction: (ReaderTapAction) -> Void
    /// Long-press loupe: `(touchPointInSlotView, slotViewSize, snapshotOfCurrentSlot)`. Fired on begin and each move.
    var onLongPressChanged: ((CGPoint, CGSize, UIImage?) -> Void)? = nil
    var onLongPressEnded: (() -> Void)? = nil
    /// Fired when the visible slot's zoom state flips (`true` = zoomed in). Use to suspend page-turn gestures.
    var onZoomStateChanged: ((Bool) -> Void)? = nil
    /// Fired after a swipe-driven page turn completes (slot index already written to the binding).
    var onSlotChanged: ((Int) -> Void)? = nil
    /// Fired when the user performs an unzoomed downward swipe to close the reader.
    var onSwipeDownDismiss: (() -> Void)? = nil
    /// Hook to obtain the live controller (for `applyColorAdjustment` / `applyMarginCrop` / `snapshotCurrentSlot`).
    var onControllerReady: ((PageCurlController) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let style: UIPageViewController.TransitionStyle = (transitionStyle == .curl) ? .pageCurl : .scroll
        let options: [UIPageViewController.OptionsKey: Any] = (style == .scroll)
            ? [.interPageSpacing: 16]
            : [:]
        let pvc = FullscreenPageViewController(
            transitionStyle: style,
            navigationOrientation: .horizontal,
            options: options
        )
        pvc.hidesSystemBars = hidesSystemBars
        pvc.edgesForExtendedLayout = .all
        pvc.extendedLayoutIncludesOpaqueBars = true
        pvc.additionalSafeAreaInsets = .zero
        // Decode page bitmaps at the device's native resolution (capped) so pages stay crisp without 2x oversizing.
        let nativeLongSide = max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height)
        EPUBDocument.defaultPageMaxPixelDimension = nativeLongSide
        let coordinator = context.coordinator
        pvc.dataSource = coordinator
        pvc.delegate = coordinator
        pvc.view.backgroundColor = darkBackground ? .black : .systemBackground
        // Disable the built-in tap recognizer on pageCurl so our own tap zones / double-tap zoom handle taps.
        if style == .pageCurl {
            for recognizer in pvc.gestureRecognizers where recognizer is UITapGestureRecognizer {
                recognizer.isEnabled = false
            }
        }

        coordinator.pageViewController = pvc
        coordinator.installDismissGesture(on: pvc)
        coordinator.displayedSlotIndex = min(max(currentSlotIndex, 0), max(0, slots.count - 1))
        coordinator.lastSlotsRevision = slotsRevision
        coordinator.lastSlotCount = slots.count
        coordinator.lastDirection = direction
        coordinator.lastDocumentID = ObjectIdentifier(document)
        coordinator.lastConfiguration = coordinator.makeConfiguration()

        if let initial = coordinator.viewController(forSlotIndex: coordinator.displayedSlotIndex) {
            pvc.setViewControllers([initial], direction: .forward, animated: false)
            coordinator.warmNeighbours(of: coordinator.displayedSlotIndex)
        }
        onControllerReady?(PageCurlController(coordinator: coordinator))
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        let coord = context.coordinator
        coord.parent = self

        if let fullPVC = pvc as? FullscreenPageViewController, fullPVC.hidesSystemBars != hidesSystemBars {
            fullPVC.hidesSystemBars = hidesSystemBars
            fullPVC.updateSystemBarAppearance()
        }

        let darkChanged = coord.lastConfiguration?.darkBackground != darkBackground
        if darkChanged {
            pvc.view.backgroundColor = darkBackground ? .black : .systemBackground
        }

        // 1. Structural change -> drop every cached slot controller.
        let structuralChange = coord.lastSlotsRevision != slotsRevision
            || coord.lastSlotCount != slots.count
            || coord.lastDirection != direction
            || coord.lastDocumentID != ObjectIdentifier(document)
        if structuralChange {
            coord.invalidateCache()
            coord.lastSlotsRevision = slotsRevision
            coord.lastSlotCount = slots.count
            coord.lastDirection = direction
            coord.lastDocumentID = ObjectIdentifier(document)
        }

        // 2. In-place configuration change (sliders, crop toggle, theme, tap zones): no rebuild.
        let configuration = coord.makeConfiguration()
        if !structuralChange, coord.lastConfiguration != configuration {
            coord.applyConfigurationToLiveControllers(configuration)
        }
        coord.lastConfiguration = configuration

        // 3. Page navigation.
        let clampedTarget = min(max(currentSlotIndex, 0), max(0, slots.count - 1))
        let indexChanged = coord.displayedSlotIndex != clampedTarget
        guard structuralChange || indexChanged else { return }

        let oldIndex = coord.displayedSlotIndex
        coord.displayedSlotIndex = clampedTarget
        guard slots.indices.contains(clampedTarget) else { return }

        let animated = indexChanged && !structuralChange && abs(clampedTarget - oldIndex) == 1
        let navDirection: UIPageViewController.NavigationDirection
        if direction == .rtl {
            // In RTL, advancing (clampedTarget > oldIndex) turns from left to right (.reverse in UIKit LTR coordinates).
            navDirection = (clampedTarget > oldIndex) ? .reverse : .forward
        } else {
            navDirection = (clampedTarget >= oldIndex) ? .forward : .reverse
        }

        let applyTarget: () -> Void = { [weak pvc, weak coord] in
            guard let pvc, let coord else { return }
            let targetIndex = min(max(coord.displayedSlotIndex, 0), max(0, coord.parent.slots.count - 1))
            guard let refreshed = coord.viewController(forSlotIndex: targetIndex) else { return }
            pvc.setViewControllers([refreshed], direction: navDirection, animated: animated) { _ in
                coord.warmNeighbours(of: targetIndex)
            }
            if structuralChange {
                // UIPageViewController (.pageCurl) can silently ignore setViewControllers called during a
                // SwiftUI rotation layout pass even when transitionCoordinator is nil; verify on the next turn.
                DispatchQueue.main.async { [weak pvc, weak coord] in
                    guard let pvc, let coord else { return }
                    let currentIndex = min(max(coord.displayedSlotIndex, 0), max(0, coord.parent.slots.count - 1))
                    guard let expected = coord.viewController(forSlotIndex: currentIndex),
                          pvc.viewControllers?.first !== expected else { return }
                    pvc.setViewControllers([expected], direction: .forward, animated: false) { _ in
                        coord.warmNeighbours(of: currentIndex)
                    }
                }
            }
        }

        if let transitionCoordinator = activeTransitionCoordinator(from: pvc) {
            // UIKit can silently drop setViewControllers during an active rotation transition; re-apply afterwards.
            transitionCoordinator.animate(alongsideTransition: nil) { _ in
                applyTarget()
            }
        } else {
            applyTarget()
        }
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

    static func dismantleUIViewController(_ pvc: UIPageViewController, coordinator: Coordinator) {
        coordinator.invalidateCache()
        coordinator.document.cancelPrefetch()
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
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
                  let view = pageViewController?.view else {
                return true
            }
            guard parent.canSwipeDownToDismiss, parent.onSwipeDownDismiss != nil else { return false }
            guard let current = currentController(), current.canBeginSwipeDownDismiss else { return false }
            let v = pan.velocity(in: view)
            // Require a clearly downward vertical swipe so horizontal page turns never get intercepted.
            return v.y > 40 && v.y > abs(v.x) * 1.5
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === dismissPanGesture && otherGestureRecognizer is UIPanGestureRecognizer
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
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
                options: [.allowUserInteraction, .beginFromCurrentState]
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
                interactionMode: parent.interactionMode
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
                configuration: makeConfiguration()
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
                guard let self, index == self.displayedSlotIndex || !zoomed else { return }
                self.parent.onZoomStateChanged?(zoomed)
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

        // UIKit calls "Before" when swiping left-to-right (towards visual left).
        // In RTL manga, visual left = NEXT page (+1). In LTR, visual left = PREVIOUS page (-1).
        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let slotVC = viewController as? ReaderSlotViewController else { return nil }
            let target = (parent.direction == .rtl) ? (slotVC.slotIndex + 1) : (slotVC.slotIndex - 1)
            return self.viewController(forSlotIndex: target)
        }

        // UIKit calls "After" when swiping right-to-left (towards visual right).
        // In RTL manga, visual right = PREVIOUS page (-1). In LTR, visual right = NEXT page (+1).
        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let slotVC = viewController as? ReaderSlotViewController else { return nil }
            let target = (parent.direction == .rtl) ? (slotVC.slotIndex - 1) : (slotVC.slotIndex + 1)
            return self.viewController(forSlotIndex: target)
        }

        // MARK: UIPageViewControllerDelegate

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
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
            transitionCompleted completed: Bool
        ) {
            guard completed,
                  let current = pageViewController.viewControllers?.first as? ReaderSlotViewController else {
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

/// Imperative handle to the live page container (for slider-driven colour changes and loupe snapshots).
@MainActor
final class PageCurlController {
    private weak var coordinator: PageCurlContainer.Coordinator?

    fileprivate init(coordinator: PageCurlContainer.Coordinator) {
        self.coordinator = coordinator
    }

    /// Applies the adjustment to the visible slot and every cached neighbour immediately (60 fps safe).
    func applyColorAdjustment(_ adjustment: ColorAdjustment) {
        guard let coordinator else { return }
        var configuration = coordinator.makeConfiguration()
        configuration.colorAdjustment = adjustment
        coordinator.lastConfiguration = configuration
        coordinator.applyConfigurationToLiveControllers(configuration)
    }

    func applyMarginCrop(_ enabled: Bool) {
        guard let coordinator else { return }
        var configuration = coordinator.makeConfiguration()
        configuration.marginCropEnabled = enabled
        coordinator.lastConfiguration = configuration
        coordinator.applyConfigurationToLiveControllers(configuration)
    }

    /// Image of what is currently on screen for the visible slot (crop + colour included), for the loupe.
    func snapshotCurrentSlot() -> UIImage? {
        coordinator?.currentController()?.makeSnapshot()
    }
}

/// `UIPageViewController` subclass that reliably hides the status bar and home indicator
/// during fullscreen manga reading and extends edge-to-edge under safe areas.
private final class FullscreenPageViewController: UIPageViewController {
    var hidesSystemBars: Bool = true

    override var prefersStatusBarHidden: Bool { hidesSystemBars }
    override var prefersHomeIndicatorAutoHidden: Bool { hidesSystemBars }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var childForStatusBarHidden: UIViewController? { nil }
    override var childForHomeIndicatorAutoHidden: UIViewController? { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateSystemBarAppearance()
    }

    func updateSystemBarAppearance() {
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        parent?.setNeedsStatusBarAppearanceUpdate()
        parent?.setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
}
