import ShioriCore
import SwiftUI
import UIKit

/// Renders either a single page or a composited 2-page spread image inside a smooth pinch-to-zoom UIScrollView.
struct ZoomableSpreadView: UIViewRepresentable {
    let image: UIImage?
    let backgroundColor: UIColor
    let tapZonesEnabled: Bool
    let interactionMode: ReaderInteractionMode
    let direction: ReadingDirection
    let onTapAction: (ReaderTapAction) -> Void
    let onLongPressLocation: ((CGPoint, CGSize) -> Void)?
    let onLongPressEnded: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            interactionMode: interactionMode,
            direction: direction,
            onTapAction: onTapAction,
            onLongPressLocation: onLongPressLocation,
            onLongPressEnded: onLongPressEnded
        )
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.5
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = backgroundColor
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.32
        scrollView.addGestureRecognizer(longPress)

        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView
        context.coordinator.tapZonesEnabled = tapZonesEnabled
        imageView.image = image
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        scrollView.backgroundColor = backgroundColor
        context.coordinator.tapZonesEnabled = tapZonesEnabled
        context.coordinator.interactionMode = interactionMode
        context.coordinator.direction = direction
        context.coordinator.onTapAction = onTapAction
        context.coordinator.onLongPressLocation = onLongPressLocation
        context.coordinator.onLongPressEnded = onLongPressEnded

        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            if scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        var tapZonesEnabled: Bool = true
        var interactionMode: ReaderInteractionMode
        var direction: ReadingDirection
        var onTapAction: (ReaderTapAction) -> Void
        var onLongPressLocation: ((CGPoint, CGSize) -> Void)?
        var onLongPressEnded: (() -> Void)?

        init(
            interactionMode: ReaderInteractionMode,
            direction: ReadingDirection,
            onTapAction: @escaping (ReaderTapAction) -> Void,
            onLongPressLocation: ((CGPoint, CGSize) -> Void)?,
            onLongPressEnded: (() -> Void)?
        ) {
            self.interactionMode = interactionMode
            self.direction = direction
            self.onTapAction = onTapAction
            self.onLongPressLocation = onLongPressLocation
            self.onLongPressEnded = onLongPressEnded
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let zoomScale: CGFloat = 2.4
                let w = scrollView.bounds.width / zoomScale
                let h = scrollView.bounds.height / zoomScale
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scrollView.zoom(to: rect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            let location = gesture.location(in: scrollView)
            let width = max(scrollView.bounds.width, 1)
            let height = max(scrollView.bounds.height, 1)
            let xRatio = Double(location.x / width)
            let yRatio = Double(location.y / height)

            if !tapZonesEnabled {
                onTapAction(.toggleHUD)
                return
            }

            let action = interactionMode.tapAction(
                normalizedX: xRatio,
                normalizedY: yRatio,
                direction: direction
            )
            onTapAction(action)
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let scrollView else { return }
            switch gesture.state {
            case .began, .changed:
                let point = gesture.location(in: scrollView)
                onLongPressLocation?(point, scrollView.bounds.size)
            case .ended, .cancelled, .failed:
                onLongPressEnded?()
            default:
                break
            }
        }
    }
}

/// Composites two manga pages side-by-side into a crisp two-page spread with a subtle central spine gutter shadow.
enum SpreadImageComposer {
    static func compose(
        left: UIImage?,
        right: UIImage?,
        darkBackground: Bool,
        expectedDoublePage: Bool = false
    ) -> UIImage? {
        switch (left, right) {
        case (let l?, nil):
            guard expectedDoublePage else { return l }
            return renderHalfSpread(image: l, isLeftSide: true, darkBackground: darkBackground)
        case (nil, let r?):
            guard expectedDoublePage else { return r }
            return renderHalfSpread(image: r, isLeftSide: false, darkBackground: darkBackground)
        case (nil, nil):
            return nil
        case (let l?, let r?):
            let targetHeight = max(l.size.height, r.size.height)
            let lWidth = l.size.width * (targetHeight / max(l.size.height, 1))
            let rWidth = r.size.width * (targetHeight / max(r.size.height, 1))
            let totalSize = CGSize(width: lWidth + rWidth, height: targetHeight)

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
            return renderer.image { ctx in
                let cg = ctx.cgContext
                (darkBackground ? UIColor.black : UIColor.white).setFill()
                cg.fill(CGRect(origin: .zero, size: totalSize))

                l.draw(in: CGRect(x: 0, y: 0, width: lWidth, height: targetHeight))
                r.draw(in: CGRect(x: lWidth, y: 0, width: rWidth, height: targetHeight))

                // Subtle book center gutter crease (紙のノド影)
                let gutterWidth = max(14, totalSize.width * 0.016)
                let gutterRect = CGRect(x: lWidth - gutterWidth / 2, y: 0, width: gutterWidth, height: targetHeight)
                let colors = [
                    UIColor.clear.cgColor,
                    UIColor.black.withAlphaComponent(0.24).cgColor,
                    UIColor.clear.cgColor
                ] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.5, 1]) {
                    cg.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: gutterRect.minX, y: 0),
                        end: CGPoint(x: gutterRect.maxX, y: 0),
                        options: []
                    )
                }
            }
        }
    }

    private static func renderHalfSpread(image: UIImage, isLeftSide: Bool, darkBackground: Bool) -> UIImage {
        let pageW = max(image.size.width, 1)
        let pageH = max(image.size.height, 1)
        let totalSize = CGSize(width: pageW * 2, height: pageH)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            (darkBackground ? UIColor.black : UIColor.white).setFill()
            cg.fill(CGRect(origin: .zero, size: totalSize))
            let drawX: CGFloat = isLeftSide ? 0 : pageW
            image.draw(in: CGRect(x: drawX, y: 0, width: pageW, height: pageH))
        }
    }
}
