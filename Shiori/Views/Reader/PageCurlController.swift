import ShioriCore
import SwiftUI
import UIKit

/// The text page on screen in the paged reader.
struct TextPositionSnapshot: Equatable {
    var pageIndex: Int
    var subPageIndex: Int
    var subPageCount: Int
    var progress: Double

    var isAtChapterEnd: Bool { subPageCount > 0 && subPageIndex >= subPageCount - 1 }
}

/// Imperative handle to the live page container (for slider-driven colour changes and loupe snapshots).
@MainActor
final class PageCurlController {
    private weak var coordinator: PageCurlContainer.Coordinator?

    init(coordinator: PageCurlContainer.Coordinator) {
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

    /// Turns one page in reading order: inside a text chapter first, then to the neighbouring slot.
    func step(by delta: Int) {
        coordinator?.step(by: delta)
    }

    /// `nil` while an image slot is visible, or while its chapter is still paginating.
    func currentTextPosition() -> TextPositionSnapshot? {
        coordinator?.currentTextPosition()
    }

    /// Layout and page of the text on screen: a bookmark belongs to this page exactly when
    /// `layout.pageIndex(forProgress:)` of its position equals `subPageIndex`.
    func activeTextPageMatch() -> (layout: TextChapterLayout, subPageIndex: Int)? {
        coordinator?.activeTextPageMatch()
    }

    /// Goes to a page, and to a position inside it for text chapters.
    func jump(_ request: ReaderJumpRequest) {
        coordinator?.jump(request)
    }

    /// Called when a text chapter finishes paginating.
    var onTextLayoutReady: (() -> Void)? {
        get { coordinator?.onTextLayoutReady }
        set { coordinator?.onTextLayoutReady = newValue }
    }

    /// Reading direction of what is on screen (text follows its writing mode), for arrow keys.
    var pageDirection: ReadingDirection? {
        coordinator.map { $0.direction(ofSlot: $0.displayedSlotIndex) }
    }

    /// Image of what is currently on screen for the visible slot (crop + colour included), for the loupe.
    func snapshotCurrentSlot() -> UIImage? {
        coordinator?.currentController()?.makeSnapshot()
    }
}

/// `UIPageViewController` subclass that reliably hides the status bar and home indicator
/// during fullscreen manga reading and extends edge-to-edge under safe areas.
final class FullscreenPageViewController: UIPageViewController {
    var hidesSystemBars: Bool = true
    /// Size or safe area changed (text pages are laid out for both).
    var onViewportChange: (() -> Void)?

    override var prefersStatusBarHidden: Bool { hidesSystemBars }
    override var prefersHomeIndicatorAutoHidden: Bool { hidesSystemBars }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var childForStatusBarHidden: UIViewController? { nil }
    override var childForHomeIndicatorAutoHidden: UIViewController? { nil }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        (dataSource as? PageCurlContainer.Coordinator)?.turnPage(accessibilityScroll: direction) ?? false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateSystemBarAppearance()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onViewportChange?()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        onViewportChange?()
    }

    func updateSystemBarAppearance() {
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        parent?.setNeedsStatusBarAppearanceUpdate()
        parent?.setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
}

extension PageCurlContainer.Coordinator {
    func activeTextPageMatch() -> (layout: TextChapterLayout, subPageIndex: Int)? {
        guard !awaitsViewport, let layout = textLayout(forSlot: displayedSlotIndex) else { return nil }
        return (layout, displayedPage.subPageIndex)
    }

    /// VoiceOver's three-finger swipe turns pages like a finger swipe: it moves the content, so in a right-to-left
    /// book swiping right reveals the next page.
    func turnPage(accessibilityScroll scroll: UIAccessibilityScrollDirection) -> Bool {
        let isRightToLeft = direction(ofSlot: displayedSlotIndex) == .rtl
        let delta: Int
        switch scroll {
            case .right: delta = isRightToLeft ? 1 : -1
            case .left: delta = isRightToLeft ? -1 : 1
            case .next: delta = 1
            case .previous: delta = -1
            default: return false
        }
        guard page(displayedPage, steppedBy: delta) != nil else { return false }
        step(by: delta)
        UIAccessibility.post(notification: .pageScrolled, argument: pageAnnouncement())
        return true
    }

    private func pageAnnouncement() -> String {
        guard parent.slots.indices.contains(displayedSlotIndex) else { return "" }
        let label = parent.slots[displayedSlotIndex].label(totalPages: document.pageCount)
        guard let layout = textLayout(forSlot: displayedSlotIndex), layout.pageCount > 1 else { return label }
        return "\(label), \(displayedPage.subPageIndex + 1) / \(layout.pageCount)"
    }
}
