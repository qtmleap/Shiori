import ShioriCore
import SwiftUI
import UIKit

extension PageCurlContainer {
    // MARK: Coordinator

    /// Owns the page cursor (`displayedPage`: slot + text page inside it), the live slot controllers and every page
    /// turn. Swipes, taps and jumps all go through the same `UIPageViewController`, so a text chapter turns exactly
    /// like manga pages. SwiftUI only sees the slot index; pages inside a chapter stay in here.
    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
        UIGestureRecognizerDelegate
    {
        var parent: PageCurlContainer
        weak var pageViewController: UIPageViewController?
        private var dismissPanGesture: UIPanGestureRecognizer?

        /// The page on screen, or the one being turned to while an animation runs.
        var displayedPage = ReaderPageAddress(slotIndex: 0, subPageIndex: 0)
        var displayedSlotIndex: Int {
            displayedPage.slotIndex
        }

        var lastSlotsRevision: Int = -1
        var lastSlotCount: Int = -1
        var lastDirection: ReadingDirection = .rtl
        var lastDocumentID: ObjectIdentifier?
        var lastConfiguration: ReaderSlotConfiguration?

        /// Live slot controllers per page, and their use order (front = most recently used).
        var cache: [ReaderPageAddress: ReaderSlotViewController] = [:]
        var lruOrder: [ReaderPageAddress] = []
        /// Swipe neighbours handed to UIKit without caching them; they still follow live setting changes.
        let uncachedNeighbours = NSHashTable<ReaderSlotViewController>.weakObjects()

        // Text pagination

        let textPagination = TextPaginationCache()
        /// Text slots seen so far. `textPagination` digests the whole chapter per lookup, too slow for the many
        /// lookups of one turn.
        var slotPaginationStates: [Int: SlotPaginationState] = [:]
        let paginationTasks = PaginationTaskBag()
        /// Bumped by every navigation: first page, jump, reload, reflow, adopted swipe and committed step.
        var navigationToken = 0
        /// What to do once a pending chapter has a page count.
        var pendingJumpProgress: [Int: Double] = [:]
        var pendingAnchorAtEndSlots: Set<Int> = []
        var pendingRecordSlots: Set<Int> = []
        var lastJumpRequestID: UUID?
        /// A text chapter finished paginating (bookmark state derived from its pages may have changed).
        var onTextLayoutReady: (() -> Void)?
        var textLayoutKey: TextLayoutKey?
        /// Bumped on every reflow; text controllers from an older generation are stale.
        var textGeneration = 0
        var viewportSize: CGSize = .zero
        var viewportInsets: UIEdgeInsets = .zero
        /// The first page is a text chapter waiting for the window's geometry, so that opening paginates it once.
        var awaitsViewport = false
        private let ownProgressStore = TextProgressStore()
        var progressStore: TextProgressStore {
            parent.textProgressStore ?? ownProgressStore
        }

        /// A slot written to SwiftUI has not come back in an update yet.
        private var awaitsSlotEcho = false

        // Page-turn animation

        /// Replaceable in tests; the system setting is read-only.
        var isReduceMotionEnabled: () -> Bool = { UIAccessibility.isReduceMotionEnabled }
        var transitionToken = 0
        /// `transitionToken` of the latest interactive swipe. They differ once a newer page change took over.
        var swipeToken: Int?
        var transitionStart: CFTimeInterval?
        /// Taps received during a page turn (net steps), played once it finishes.
        var queuedSteps = 0
        var neighbourReloadPending = false
        var warmUpPending = false

        var document: EPUBDocument {
            parent.document
        }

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

        // MARK: Slot index

        /// Tells SwiftUI which slot the reader turned to.
        func writeSlotIndex(_ index: Int) {
            awaitsSlotEcho = true
            parent.currentSlotIndex = index
        }

        /// SwiftUI delivered `index`. Page turns move the cursor first, so a different index is a jump from outside.
        /// Not while a written index is still on its way: an update prepared before the write carries the previous slot,
        /// and following it would turn back during the page turn, which makes `UIPageViewController` throw.
        func slotIndexDelivered(_ index: Int) {
            guard index != displayedSlotIndex else {
                awaitsSlotEcho = false
                return
            }
            guard parent.slots.indices.contains(index) else { return }
            guard awaitsSlotEcho else { return jump(toSlot: index) }
            // Outside the update the binding holds the latest value, which tells a late update from a jump.
            DispatchQueue.main.async { [weak self] in self?.followLatestSlotIndex() }
        }

        private func followLatestSlotIndex() {
            let index = parent.currentSlotIndex
            guard !awaitsViewport, index != displayedSlotIndex, parent.slots.indices.contains(index) else { return }
            awaitsSlotEcho = false
            jump(toSlot: index)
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
                textStyle: parent.textStyle,
            )
        }
    }
}
