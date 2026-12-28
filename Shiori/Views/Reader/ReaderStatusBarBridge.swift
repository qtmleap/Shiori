import ShioriCore
import SwiftUI
import UIKit

/// Holds the live UIKit page controller without participating in SwiftUI invalidation.
@MainActor
final class ReaderControllerBox {
    var controller: PageCurlController?
}

/// Ensures `prefersStatusBarHidden` updates reliably inside SwiftUI `.fullScreenCover` presentations.
struct StatusBarHidingBridge: UIViewControllerRepresentable {
    let hidden: Bool

    func makeUIViewController(context: Context) -> HostingStatusBarController {
        let vc = HostingStatusBarController()
        vc.isStatusBarHidden = hidden
        return vc
    }

    func updateUIViewController(_ uiViewController: HostingStatusBarController, context: Context) {
        if uiViewController.isStatusBarHidden != hidden {
            uiViewController.isStatusBarHidden = hidden
            uiViewController.setNeedsStatusBarAppearanceUpdate()
            uiViewController.setNeedsUpdateOfHomeIndicatorAutoHidden()
            uiViewController.parent?.setNeedsStatusBarAppearanceUpdate()
            uiViewController.parent?.setNeedsUpdateOfHomeIndicatorAutoHidden()
            uiViewController.view.window?.rootViewController?.setNeedsStatusBarAppearanceUpdate()
        }
    }

    final class HostingStatusBarController: UIViewController {
        var isStatusBarHidden: Bool = false
        override var prefersStatusBarHidden: Bool {
            isStatusBarHidden
        }

        override var prefersHomeIndicatorAutoHidden: Bool {
            isStatusBarHidden
        }

        override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
            .fade
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            parent?.setNeedsStatusBarAppearanceUpdate()
            parent?.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }
}
