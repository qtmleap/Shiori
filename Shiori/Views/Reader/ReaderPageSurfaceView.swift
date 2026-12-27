import ShioriCore
import SwiftUI
import UIKit

// MARK: - Configuration

/// Everything a slot view controller needs to know that can change while it is alive.
struct ReaderSlotConfiguration: Equatable {
    var direction: ReadingDirection
    var darkBackground: Bool
    var marginCropEnabled: Bool
    var colorAdjustment: ColorAdjustment
    var tapZonesEnabled: Bool
    var interactionMode: ReaderInteractionMode
    /// Typography for text-only chapters (applied live, no slot rebuild).
    var textStyle: TextReadingStyle = .init()
}

// MARK: - Page surface (one page image + GPU colour overlays)

/// One page of a slot: a `UIImageView` plus a stack of lightweight `CALayer` overlays that emulate
/// `ColorAdjustment` (brightness / contrast / grayscale / invert / warmth) entirely on the GPU compositor.
/// Changing a slider only flips layer opacity/colour, so it tracks at 60 fps with no bitmap re-render.
///
/// Layer order (bottom -> top) mirrors the old CoreImage chain: contrast, grayscale, brightness, invert, warmth.
final class ReaderPageSurfaceView: UIView {
    let imageView = UIImageView()

    private let contrastBoost = CALayer() // image copy, overlay blend: S-curve (contrast > 1)
    private let contrastDim = CALayer() // 50% grey, alpha = 1 - contrast (contrast < 1)
    private let grayscale = CALayer() // grey, saturation blend -> luminosity-preserving desaturation
    private let brightness = CALayer() // white / black, alpha = |brightness|
    private let invert = CALayer() // white, difference blend -> 1 - c
    private let warmth = CALayer() // multiply by (1, 1-0.12s, 1-0.38s)

    private var overlays: [CALayer] {
        [contrastBoost, contrastDim, grayscale, brightness, invert, warmth]
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        imageView.contentMode = .scaleToFill
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)

        contrastBoost.compositingFilter = "overlayBlendMode"
        contrastBoost.contentsGravity = .resize
        contrastDim.backgroundColor = UIColor(white: 0.5, alpha: 1).cgColor
        grayscale.backgroundColor = UIColor(white: 0.5, alpha: 1).cgColor
        grayscale.compositingFilter = "saturationBlendMode"
        invert.backgroundColor = UIColor.white.cgColor
        invert.compositingFilter = "differenceBlendMode"
        warmth.compositingFilter = "multiplyBlendMode"

        for layer in overlays {
            layer.isHidden = true
            layer.actions = ["hidden": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull(),
                             "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "contentsRect": NSNull()]
            self.layer.addSublayer(layer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.frame = bounds
        for layer in overlays {
            layer.frame = bounds
        }
        CATransaction.commit()
    }

    /// Sets the bitmap and its zero-copy crop (`contentsRect`, 0...1, top-left origin).
    func setImage(_ image: UIImage?, normalizedCrop: CGRect) {
        imageView.image = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.layer.contentsRect = normalizedCrop
        contrastBoost.contents = image?.cgImage
        contrastBoost.contentsRect = normalizedCrop
        CATransaction.commit()
    }

    func setNormalizedCrop(_ crop: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageView.layer.contentsRect = crop
        contrastBoost.contentsRect = crop
        CATransaction.commit()
    }

    func apply(_ adjustment: ColorAdjustment) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let contrast = CGFloat(adjustment.contrast)
        contrastBoost.isHidden = !(contrast > 1.005)
        contrastBoost.opacity = Float(min(max(contrast - 1, 0), 1))
        contrastDim.isHidden = !(contrast < 0.995)
        contrastDim.opacity = Float(min(max(1 - contrast, 0), 1))

        grayscale.isHidden = !adjustment.grayscale

        let level = CGFloat(adjustment.brightness)
        brightness.isHidden = abs(level) < 0.005
        brightness.backgroundColor = (level > 0 ? UIColor.white : UIColor.black).cgColor
        brightness.opacity = Float(min(abs(level), 1))

        invert.isHidden = !adjustment.invertColors

        if adjustment.warmth > 0.01 {
            let strength = CGFloat(min(max(adjustment.warmth, 0), 0.85))
            warmth.backgroundColor = UIColor(red: 1.0, green: 1.0 - 0.12 * strength, blue: 1.0 - 0.38 * strength, alpha: 1)
                .cgColor
            warmth.isHidden = false
        } else {
            warmth.isHidden = true
        }
    }
}

/// Composites two manga pages side-by-side into a crisp two-page spread with a subtle central spine gutter shadow.
enum SpreadImageComposer {
    static func compose(
        left: UIImage?,
        right: UIImage?,
        darkBackground: Bool,
        expectedDoublePage: Bool = false,
    ) -> UIImage? {
        switch (left, right) {
            case (let leftImage?, nil):
                guard expectedDoublePage else { return leftImage }
                return renderHalfSpread(image: leftImage, isLeftSide: true, darkBackground: darkBackground)
            case (nil, let rightImage?):
                guard expectedDoublePage else { return rightImage }
                return renderHalfSpread(image: rightImage, isLeftSide: false, darkBackground: darkBackground)
            case (nil, nil):
                return nil
            case let (leftImage?, rightImage?):
                let targetHeight = max(leftImage.size.height, rightImage.size.height)
                let lWidth = leftImage.size.width * (targetHeight / max(leftImage.size.height, 1))
                let rWidth = rightImage.size.width * (targetHeight / max(rightImage.size.height, 1))
                let totalSize = CGSize(width: lWidth + rWidth, height: targetHeight)

                let format = UIGraphicsImageRendererFormat()
                format.scale = 1.0
                let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
                return renderer.image { ctx in
                    let cg = ctx.cgContext
                    (darkBackground ? UIColor.black : UIColor.white).setFill()
                    cg.fill(CGRect(origin: .zero, size: totalSize))

                    leftImage.draw(in: CGRect(x: 0, y: 0, width: lWidth, height: targetHeight))
                    rightImage.draw(in: CGRect(x: lWidth, y: 0, width: rWidth, height: targetHeight))

                    // Subtle book center gutter crease (紙のノド影)
                    let gutterWidth = max(14, totalSize.width * 0.016)
                    let gutterRect = CGRect(x: lWidth - gutterWidth / 2, y: 0, width: gutterWidth, height: targetHeight)
                    let colors = [
                        UIColor.clear.cgColor,
                        UIColor.black.withAlphaComponent(0.24).cgColor,
                        UIColor.clear.cgColor,
                    ] as CFArray
                    if let gradient = CGGradient(
                        colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: colors,
                        locations: [0, 0.5, 1],
                    ) {
                        cg.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: gutterRect.minX, y: 0),
                            end: CGPoint(x: gutterRect.maxX, y: 0),
                            options: [],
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
