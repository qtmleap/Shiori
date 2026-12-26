import ShioriCore
import SwiftUI
import UIKit

/// UIPageViewController-backed manga page container (page-curl, slide or fade) with RTL/LTR support.
///
/// UIKit has no fading page style: `.fade` uses the scrolling one, so swipes track the finger as with `.slide`, and
/// cross-dissolves every page change that is not a swipe (taps, contents, slider).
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
    /// Typography for text-only chapters (vertical / font / size), applied live to text slots.
    var textStyle: TextReadingStyle = .init()
    /// In-chapter reading positions, shared across slot rebuilds and container re-creation.
    var textProgressStore: TextProgressStore?
    /// Expected page area, used to paginate text until the container has been laid out in its window.
    var viewportSize: CGSize = UIScreen.main.bounds.size
    /// A page turn stayed inside the current text chapter (slot changes report `onSlotChanged` instead).
    var onTextPageTurned: (() -> Void)?
    /// Left / centre / right (and Kindle-style) tap zones resolved to a reader action.
    let onTapAction: (ReaderTapAction) -> Void
    /// Long-press loupe: `(touchPointInSlotView, slotViewSize, snapshotOfCurrentSlot)`. Fired on begin and each move.
    var onLongPressChanged: ((CGPoint, CGSize, UIImage?) -> Void)?
    var onLongPressEnded: (() -> Void)?
    /// Fired when the visible slot's zoom state flips (`true` = zoomed in). Use to suspend page-turn gestures.
    var onZoomStateChanged: ((Bool) -> Void)?
    /// Fired after a swipe-driven page turn completes (slot index already written to the binding).
    var onSlotChanged: ((Int) -> Void)?
    /// Fired when the user performs an unzoomed downward swipe to close the reader.
    var onSwipeDownDismiss: (() -> Void)?
    /// Hook to obtain the live controller (for `applyColorAdjustment` / `applyMarginCrop` / `snapshotCurrentSlot`).
    var onControllerReady: ((PageCurlController) -> Void)?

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
            options: options,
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
        coordinator.viewportSize = viewportSize
        coordinator.updateTextLayoutKey()
        coordinator.lastSlotsRevision = slotsRevision
        coordinator.lastSlotCount = slots.count
        coordinator.lastDirection = direction
        coordinator.lastDocumentID = ObjectIdentifier(document)
        coordinator.lastConfiguration = coordinator.makeConfiguration()

        coordinator.openFirstPage()
        pvc.onViewportChange = { [weak coordinator] in coordinator?.viewportDidChange() }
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

        // 2. In-place configuration change (sliders, crop toggle, theme, tap zones, text style): no rebuild.
        let configuration = coord.makeConfiguration()
        if !structuralChange, coord.lastConfiguration != configuration {
            coord.applyConfigurationToLiveControllers(configuration)
        }
        coord.lastConfiguration = configuration

        // 3. Navigation. Page turns move the coordinator first, so an index that differs here is an external jump.
        // Nothing to move while the first page still waits for the viewport.
        guard !coord.awaitsViewport else { return }
        let target = min(max(currentSlotIndex, 0), max(0, slots.count - 1))
        if structuralChange {
            coord.updateTextLayoutKey()
            coord.reload(atSlot: target)
            coord.refreshDisplayedEndState()
        } else {
            coord.reflowTextIfNeeded()
            if coord.displayedSlotIndex != target, slots.indices.contains(target) {
                coord.jump(toSlot: target)
            }
        }
    }

    static func dismantleUIViewController(_ pvc: UIPageViewController, coordinator: Coordinator) {
        coordinator.invalidateCache()
        coordinator.document.cancelPrefetch()
    }
}
