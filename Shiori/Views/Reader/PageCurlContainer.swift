import ShioriCore
import SwiftUI
import UIKit

/// UIPageViewController-backed manga page container supporting genuine iBunkoHD/S Page Curl animation
/// as well as smooth Slide transitions, with faithful RTL (Japanese right-to-left) and LTR support.
struct PageCurlContainer: UIViewControllerRepresentable {
    let slots: [SpreadSlot]
    @Binding var currentSlotIndex: Int
    let direction: ReadingDirection
    let transitionStyle: PageTransitionStyle
    let darkBackground: Bool
    let renderRevision: Int
    let contentProvider: (SpreadSlot) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let style: UIPageViewController.TransitionStyle = (transitionStyle == .curl) ? .pageCurl : .scroll
        let options: [UIPageViewController.OptionsKey: Any] = (style == .scroll)
            ? [.interPageSpacing: 16]
            : [:]
        let pvc = UIPageViewController(
            transitionStyle: style,
            navigationOrientation: .horizontal,
            options: options
        )
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        pvc.view.backgroundColor = darkBackground ? .black : .systemBackground
        // Disable built-in tap gesture on pageCurl so our own tap zones & pinch-zoom handle taps cleanly
        if style == .pageCurl {
            for recognizer in pvc.gestureRecognizers where recognizer is UITapGestureRecognizer {
                recognizer.isEnabled = false
            }
        }

        context.coordinator.pageViewController = pvc
        context.coordinator.displayedSlotIndex = currentSlotIndex
        context.coordinator.lastRenderRevision = renderRevision
        context.coordinator.lastSlotSignature = slots.map(\.pageIndices)

        if let initialVC = context.coordinator.viewController(forSlotIndex: currentSlotIndex) {
            pvc.setViewControllers([initialVC], direction: .forward, animated: false)
        }
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        pvc.view.backgroundColor = darkBackground ? .black : .systemBackground

        let newSignature = slots.map(\.pageIndices)
        let slotsChanged = (coord.lastSlotSignature != newSignature)
        let revisionChanged = (coord.lastRenderRevision != renderRevision)
        let indexChanged = (coord.displayedSlotIndex != currentSlotIndex)

        guard slotsChanged || revisionChanged || indexChanged else { return }

        let oldIndex = coord.displayedSlotIndex
        let clampedTarget = min(max(currentSlotIndex, 0), max(0, slots.count - 1))
        coord.lastSlotSignature = newSignature
        coord.lastRenderRevision = renderRevision
        coord.displayedSlotIndex = clampedTarget

        guard let targetVC = coord.viewController(forSlotIndex: clampedTarget) else { return }

        let animated = indexChanged && !slotsChanged && !revisionChanged && abs(clampedTarget - oldIndex) == 1
        let navDirection: UIPageViewController.NavigationDirection
        if direction == .rtl {
            // In RTL, advancing forward (clampedTarget > oldIndex) curls/slides from left to right (.reverse in UIKit LTR coords)
            navDirection = (clampedTarget > oldIndex) ? .reverse : .forward
        } else {
            navDirection = (clampedTarget >= oldIndex) ? .forward : .reverse
        }

        if let transitionCoordinator = pvc.transitionCoordinator {
            // UIKit's .pageCurl UIPageViewController can silently drop setViewControllers during
            // an active rotation transition; apply after the transition completes so iPad spreads render reliably.
            transitionCoordinator.animate(alongsideTransition: nil) { _ in
                if let refreshedVC = coord.viewController(forSlotIndex: clampedTarget) {
                    pvc.setViewControllers([refreshedVC], direction: navDirection, animated: false)
                }
            }
        } else {
            pvc.setViewControllers([targetVC], direction: navDirection, animated: animated)
        }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PageCurlContainer
        weak var pageViewController: UIPageViewController?
        var displayedSlotIndex: Int = 0
        var lastRenderRevision: Int = 0
        var lastSlotSignature: [[Int]] = []

        init(parent: PageCurlContainer) {
            self.parent = parent
        }

        func viewController(forSlotIndex index: Int) -> SlotHostingController? {
            guard parent.slots.indices.contains(index) else { return nil }
            let slot = parent.slots[index]
            let rootView = parent.contentProvider(slot)
            let vc = SlotHostingController(slotIndex: index, rootView: rootView)
            vc.safeAreaRegions = []
            vc.view.backgroundColor = parent.darkBackground ? .black : .systemBackground
            return vc
        }

        // UIKit calls "Before" when swiping left-to-right (towards visual left).
        // In RTL manga, visual left = NEXT page (+1). In LTR, visual left = PREVIOUS page (-1).
        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let host = viewController as? SlotHostingController else { return nil }
            let targetIndex = (parent.direction == .rtl) ? (host.slotIndex + 1) : (host.slotIndex - 1)
            return self.viewController(forSlotIndex: targetIndex)
        }

        // UIKit calls "After" when swiping right-to-left (towards visual right).
        // In RTL manga, visual right = PREVIOUS page (-1). In LTR, visual right = NEXT page (+1).
        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let host = viewController as? SlotHostingController else { return nil }
            let targetIndex = (parent.direction == .rtl) ? (host.slotIndex - 1) : (host.slotIndex + 1)
            return self.viewController(forSlotIndex: targetIndex)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            guard completed,
                  let current = pageViewController.viewControllers?.first as? SlotHostingController else {
                return
            }
            displayedSlotIndex = current.slotIndex
            if parent.currentSlotIndex != current.slotIndex {
                DispatchQueue.main.async {
                    self.parent.currentSlotIndex = current.slotIndex
                }
            }
        }
    }
}

final class SlotHostingController: UIHostingController<AnyView> {
    let slotIndex: Int

    init(slotIndex: Int, rootView: AnyView) {
        self.slotIndex = slotIndex
        super.init(rootView: rootView)
    }

    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
