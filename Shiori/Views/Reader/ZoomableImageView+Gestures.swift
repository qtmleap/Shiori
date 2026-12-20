import ShioriCore
import SwiftUI
import UIKit

extension ReaderSlotViewController {
    // MARK: Text pages

    func installTextView() {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = false
        tv.alwaysBounceVertical = true
        tv.contentInsetAdjustmentBehavior = .never
        tv.backgroundColor = .clear
        tv.textContainer.lineFragmentPadding = 0
        tv.showsHorizontalScrollIndicator = false
        view.addSubview(tv)
        textView = tv
        updateTextAppearance()
    }

    func updateTextInsets() {
        guard let tv = textView else { return }
        let maxWidth: CGFloat = 700
        let pad: CGFloat = 24
        let side = max(pad, (tv.bounds.width - maxWidth) / 2 + pad)
        tv.textContainerInset = UIEdgeInsets(top: pad + 24, left: side, bottom: pad + 40, right: side)
    }

    func updateTextAppearance() {
        guard let tv = textView, document.pages.indices.contains(slot.primaryPageIndex),
              case let .text(title, body) = document.pages[slot.primaryPageIndex].content else { return }
        let dark = configuration.darkBackground
        let warmth = configuration.colorAdjustment.warmth
        let background = if dark {
            UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)
        } else if warmth > 0.15 {
            UIColor(red: 0.96, green: 0.92, blue: 0.84, alpha: 1)
        } else {
            UIColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1)
        }
        let foreground = dark ? UIColor(white: 0.90, alpha: 1) : UIColor(red: 0.14, green: 0.12, blue: 0.10, alpha: 1)
        view.backgroundColor = background
        tv.backgroundColor = background

        func serif(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            if let descriptor = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return base
        }
        let attributed = NSMutableAttributedString()
        if let title, !title.isEmpty {
            let titleStyle = NSMutableParagraphStyle()
            titleStyle.paragraphSpacing = 16
            attributed.append(NSAttributedString(string: title + "\n", attributes: [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: foreground,
                .paragraphStyle: titleStyle,
            ]))
        }
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = 10
        attributed.append(NSAttributedString(string: body, attributes: [
            .font: serif(18, .regular),
            .foregroundColor: foreground,
            .paragraphStyle: bodyStyle,
        ]))
        if tv.attributedText.string != attributed.string || tv.attributedText.length == 0 {
            tv.attributedText = attributed
        } else {
            tv.textColor = foreground
        }
    }

    // MARK: Gestures

    func installGestures() {
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        view.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = self
        view.addGestureRecognizer(singleTap)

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

    @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        if textView != nil {
            onTapAction?(.toggleHUD)
            return
        }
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
            direction: configuration.direction,
        )
        onTapAction?(action)
    }

    @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard textView == nil else { return }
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
        guard textView == nil else { return }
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
        guard contentView.bounds.width > 0, contentView.bounds.height > 0 else { return pageStates.first?.image }
        let format = UIGraphicsImageRendererFormat.preferred()
        let renderer = UIGraphicsImageRenderer(bounds: contentView.bounds, format: format)
        return renderer.image { _ in
            contentView.drawHierarchy(in: contentView.bounds, afterScreenUpdates: false)
        }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        textView == nil ? contentView : nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        reportZoomIfNeeded(force: false)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        reportZoomIfNeeded(force: false)
        if scale > 1.35 { loadHiResIfNeeded() }
    }

    func reportZoomIfNeeded(force: Bool) {
        let zoomed = scrollView.zoomScale > 1.02
        guard force || zoomed != isZoomedReported, isVisible || force || !zoomed else { return }
        isZoomedReported = zoomed
        onZoomStateChanged?(slotIndex, zoomed)
    }
}
