import Observation
import ShioriCore
import SwiftUI
import UIKit

/// Isolated loupe state. Lives outside `ReaderView`'s `@State` so a long-press drag (touch point changes on every
/// frame) only re-evaluates `LoupeOverlayView`, never the reader body or HUD.
@Observable
@MainActor
final class LoupeState {
    var touchPoint: CGPoint?
    var containerSize: CGSize = .zero
    var snapshotImage: UIImage?

    var isActive: Bool {
        touchPoint != nil
    }

    func update(point: CGPoint, size: CGSize, image: UIImage?) {
        if let image {
            snapshotImage = image
        }
        if size.width > 0, size.height > 0, containerSize != size {
            containerSize = size
        }
        touchPoint = point
    }

    func end() {
        touchPoint = nil
        snapshotImage = nil
    }
}

/// iBunkoHD-inspired circular magnifying loupe (拡大ルーペ) for inspecting tiny furigana or fine manga artwork
/// without zooming the entire page. Reads `LoupeState` itself so only this view is invalidated while dragging.
struct LoupeOverlayView: View {
    let state: LoupeState
    let magnification: Double

    private let loupeDiameter: CGFloat = 164

    var body: some View {
        if let touchPoint = state.touchPoint, let image = state.snapshotImage, state.containerSize.width > 0 {
            loupe(image: image, touchPoint: touchPoint, containerSize: state.containerSize)
        }
    }

    private func loupe(image: UIImage, touchPoint: CGPoint, containerSize: CGSize) -> some View {
        let fittedRect = aspectFitRect(imageSize: image.size, in: containerSize)
        let clampedX = min(max(touchPoint.x, fittedRect.minX), fittedRect.maxX)
        let clampedY = min(max(touchPoint.y, fittedRect.minY), fittedRect.maxY)

        // Offset loupe slightly above finger so finger never hides the magnified text
        let loupeX = min(max(touchPoint.x, loupeDiameter / 2 + 12), containerSize.width - loupeDiameter / 2 - 12)
        let preferredY = touchPoint.y - loupeDiameter * 0.78
        let loupeY = preferredY > loupeDiameter / 2 + 16 ? preferredY : min(
            touchPoint.y + loupeDiameter * 0.78,
            containerSize.height - loupeDiameter / 2 - 16,
        )

        // Compute normalized focal point inside the image
        let normX = (clampedX - fittedRect.minX) / max(fittedRect.width, 1)
        let normY = (clampedY - fittedRect.minY) / max(fittedRect.height, 1)

        let scaledW = fittedRect.width * magnification
        let scaledH = fittedRect.height * magnification
        let offsetX = (0.5 - normX) * scaledW
        let offsetY = (0.5 - normY) * scaledH

        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: scaledW, height: scaledH)
                .offset(x: offsetX, y: offsetY)
                .frame(width: loupeDiameter, height: loupeDiameter)
                .background(Color.black)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(.white.opacity(0.92), lineWidth: 3),
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.5)
                        .padding(2),
                )
                .overlay(
                    // Subtle crosshair center dot
                    Circle()
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: 5, height: 5),
                )
                .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
        }
        .position(x: loupeX, y: loupeY)
        .allowsHitTesting(false)
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(
            x: (container.width - width) / 2,
            y: (container.height - height) / 2,
            width: width,
            height: height,
        )
    }
}
