import ShioriCore
import SwiftUI
import UIKit

extension ReaderSlotViewController {
    // MARK: Gestures

    func installGestures() {
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.delegate = self
        view.addGestureRecognizer(singleTap)
        // Text pages have no zoom or long-press loupe, so their taps need not wait for a possible double tap. A long
        // press looks a word up; it fails as soon as the finger lifts and never delays a tap.
        guard !isTextSlot else {
            if let textPageView {
                singleTap.require(toFail: textPageView.lookUp.longPress)
            }
            return
        }

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        view.addGestureRecognizer(doubleTap)
        singleTap.require(toFail: doubleTap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.32
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer,
    ) -> Bool {
        false
    }

    /// The retry button keeps its own taps; around the error the reader still turns pages and shows the HUD.
    func shouldReceiveReaderTouch(in touchedView: UIView?) -> Bool {
        guard !loadErrorView.isHidden, let touchedView else { return true }
        return !touchedView.isDescendant(of: loadErrorView)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        shouldReceiveReaderTouch(in: touch.view)
    }

    @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard textPageView?.lookUp.consumesTap != true else { return }
        guard configuration.tapZonesEnabled else {
            onTapAction?(.toggleHUD)
            return
        }
        let location = gesture.location(in: view)
        let width = max(view.bounds.width, 1)
        let height = max(view.bounds.height, 1)
        let action = configuration.interactionMode.tapAction(
            normalizedX: Double(location.x / width),
            normalizedY: Double(location.y / height),
            direction: pageDirection,
        )
        onTapAction?(action)
    }

    @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: contentView)
            let zoom: CGFloat = 2.4
            let width = scrollView.bounds.width / zoom
            let height = scrollView.bounds.height / zoom
            scrollView.zoom(
                to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
                animated: true,
            )
        }
    }

    @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
            case .began:
                loupeSnapshot = makeSnapshot()
                fallthrough
            case .changed:
                onLongPressChanged?(gesture.location(in: view), view.bounds.size, loupeSnapshot)
            case .ended, .cancelled, .failed:
                loupeSnapshot = nil
                onLongPressEnded?()
            default:
                break
        }
    }

    /// What the reader currently shows for this slot (crop + colour overlays included), for the loupe.
    func makeSnapshot() -> UIImage? {
        if let textPageView {
            return makeTextSnapshot(of: textPageView)
        }
        guard contentView.bounds.width > 0, contentView.bounds.height > 0 else { return pageStates.first?.image }
        let format = UIGraphicsImageRendererFormat.preferred()
        let renderer = UIGraphicsImageRenderer(bounds: contentView.bounds, format: format)
        return renderer.image { _ in
            contentView.drawHierarchy(in: contentView.bounds, afterScreenUpdates: false)
        }
    }

    /// Text slots leave `contentView` empty; their page view fills the slot. It is plain Core Graphics drawing, so it
    /// renders even before the page has been on screen.
    private func makeTextSnapshot(of pageView: PaginatedTextPageView) -> UIImage? {
        guard pageView.bounds.width > 0, pageView.bounds.height > 0 else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: pageView.bounds, format: .preferred())
        return renderer.image { pageView.layer.render(in: $0.cgContext) }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        isTextSlot ? nil : contentView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        reportZoomIfNeeded(force: false)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        reportZoomIfNeeded(force: false)
        if scale > 1.35 {
            loadHiResIfNeeded()
        }
    }

    func reportZoomIfNeeded(force: Bool) {
        let zoomed = scrollView.zoomScale > 1.02
        guard force || zoomed != isZoomedReported, isVisible || force || !zoomed else { return }
        isZoomedReported = zoomed
        onZoomStateChanged?(slotIndex, zoomed)
    }
}
