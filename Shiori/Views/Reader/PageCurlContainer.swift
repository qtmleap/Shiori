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
}
