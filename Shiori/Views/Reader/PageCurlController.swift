import ShioriCore
import SwiftUI
import UIKit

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

    /// Image of what is currently on screen for the visible slot (crop + colour included), for the loupe.
    func snapshotCurrentSlot() -> UIImage? {
        coordinator?.currentController()?.makeSnapshot()
    }
}

/// `UIPageViewController` subclass that reliably hides the status bar and home indicator
/// during fullscreen manga reading and extends edge-to-edge under safe areas.
final class FullscreenPageViewController: UIPageViewController {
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
