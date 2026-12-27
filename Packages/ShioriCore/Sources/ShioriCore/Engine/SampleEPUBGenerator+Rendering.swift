import Foundation
import UIKit

extension SampleEPUBGenerator {
    /// Fixed scale and standard range: the device's screen would make every page bitmap several times larger.
    private static func makeRenderer(size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    static func renderCoverPage(spec: SampleSpec) -> Data {
        let accent = color(hex: spec.accentHex)
        let secondary = color(hex: spec.secondaryHex)
        let size = CGSize(width: 900, height: 1280)
        let renderer = makeRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext

            let colors = [secondary.cgColor, secondary.withAlphaComponent(0.82).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }

            let frameRect = CGRect(x: 56, y: 56, width: size.width - 112, height: size.height - 112)
            cg.setStrokeColor(UIColor(white: 1.0, alpha: 0.25).cgColor)
            cg.setLineWidth(3)
            cg.stroke(frameRect)

            let ribbonPath = UIBezierPath()
            ribbonPath.move(to: CGPoint(x: 680, y: 0))
            ribbonPath.addLine(to: CGPoint(x: 780, y: 0))
            ribbonPath.addLine(to: CGPoint(x: 780, y: 460))
            ribbonPath.addLine(to: CGPoint(x: 730, y: 410))
            ribbonPath.addLine(to: CGPoint(x: 680, y: 460))
            ribbonPath.close()
            accent.setFill()
            ribbonPath.fill()

            UIColor(red: 0.98, green: 0.94, blue: 0.84, alpha: 0.92).setFill()
            UIBezierPath(ovalIn: CGRect(x: 130, y: 180, width: 210, height: 210)).fill()

            let hillPath = UIBezierPath()
            hillPath.move(to: CGPoint(x: 56, y: 1020))
            hillPath.addCurve(
                to: CGPoint(x: 844, y: 980),
                controlPoint1: CGPoint(x: 320, y: 760),
                controlPoint2: CGPoint(x: 610, y: 1080),
            )
            hillPath.addLine(to: CGPoint(x: 844, y: 1224))
            hillPath.addLine(to: CGPoint(x: 56, y: 1224))
            hillPath.close()
            accent.withAlphaComponent(0.75).setFill()
            hillPath.fill()

            UIColor(red: 0.96, green: 0.93, blue: 0.87, alpha: 0.96).setFill()
            cg.fill(CGRect(x: 0, y: 1020, width: size.width, height: 170))

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 74, weight: .heavy),
                .foregroundColor: UIColor.white,
            ]
            (spec.title as NSString).draw(in: CGRect(x: 110, y: 470, width: 680, height: 180), withAttributes: titleAttrs)

            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 36, weight: .medium),
                .foregroundColor: UIColor(white: 0.94, alpha: 0.9),
            ]
            ("— \(spec.subtitle) —" as NSString).draw(
                in: CGRect(x: 114, y: 585, width: 660, height: 80),
                withAttributes: subAttrs,
            )

            let authorAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: secondary,
            ]
            ("著：\(spec.author)   |   SHIORI SAMPLE EPUB" as NSString).draw(
                in: CGRect(x: 90, y: 1068, width: 720, height: 60),
                withAttributes: authorAttrs,
            )

            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 24, weight: .bold),
                .foregroundColor: accent,
            ]
            ("右開き・\(spec.isVerticalText ? "縦書き" : "固定レイアウト") EPUB 3.0 サンプル" as NSString).draw(
                in: CGRect(x: 90, y: 1122, width: 720, height: 45),
                withAttributes: badgeAttrs,
            )
        }
        return image.jpegData(compressionQuality: 0.86) ?? Data()
    }

    static func renderMangaInteriorPage(spec: SampleSpec, pageNumber: Int) -> Data {
        let accent = color(hex: spec.accentHex)
        let size = CGSize(width: 900, height: 1280)
        let renderer = makeRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext

            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            let marginX: CGFloat = 92
            let marginY: CGFloat = 108
            let contentRect = CGRect(x: marginX, y: marginY, width: size.width - marginX * 2, height: size.height - marginY * 2)

            let topPanel = CGRect(x: contentRect.minX, y: contentRect.minY, width: contentRect.width, height: 340)
            let midRightPanel = CGRect(
                x: contentRect.midX + 12,
                y: topPanel.maxY + 26,
                width: contentRect.width / 2 - 12,
                height: 340,
            )
            let midLeftPanel = CGRect(
                x: contentRect.minX,
                y: topPanel.maxY + 26,
                width: contentRect.width / 2 - 12,
                height: 340,
            )
            let bottomPanel = CGRect(
                x: contentRect.minX,
                y: midLeftPanel.maxY + 26,
                width: contentRect.width,
                height: contentRect.maxY - (midLeftPanel.maxY + 26),
            )

            for (idx, rect) in [topPanel, midRightPanel, midLeftPanel, bottomPanel].enumerated() {
                let tone = (idx + pageNumber) % 2 == 0 ? UIColor(white: 0.95, alpha: 1) : UIColor(white: 0.91, alpha: 1)
                tone.setFill()
                cg.fill(rect)

                if idx == 0 {
                    cg.saveGState()
                    cg.clip(to: rect)
                    cg.setStrokeColor(UIColor(white: 0.78, alpha: 1).cgColor)
                    cg.setLineWidth(1.5)
                    for step in stride(from: -rect.height, to: rect.width + rect.height, by: 24) {
                        cg.move(to: CGPoint(x: rect.minX + step, y: rect.minY))
                        cg.addLine(to: CGPoint(x: rect.minX + step - 120, y: rect.maxY))
                    }
                    cg.strokePath()
                    cg.restoreGState()
                }

                UIColor(white: 0.12, alpha: 1).setStroke()
                cg.setLineWidth(4.5)
                cg.stroke(rect)
            }

            let bubble1 = CGRect(x: topPanel.maxX - 310, y: topPanel.minY + 34, width: 270, height: 180)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: bubble1).fill()
            UIColor.black.setStroke()
            let b1Path = UIBezierPath(ovalIn: bubble1)
            b1Path.lineWidth = 3.5
            b1Path.stroke()

            let dialogue1 = [
                "「本棚から選ぶ\n  この手触りが\n  好きなんだ」",
                "「見開きズレも\n  ワンタップで\n  直せるよ！」",
                "「細かい文字は\n  ルーペで拡大\n  してみてね」",
                "「お気に入りの\n  ページには\n  栞を挟もう」",
            ][pageNumber % 4]

            (dialogue1 as NSString).draw(in: bubble1.insetBy(dx: 36, dy: 34), withAttributes: [
                .font: UIFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: UIColor(white: 0.1, alpha: 1),
            ])

            let smallNote = "【ルーペ確認用の細かい文字】\nしおり機能・余白トリミング・色調補正・\nページカール演出がすべて動作します。\nJellyfin サーバーともクイックコネクト対応。"
            (smallNote as NSString).draw(in: midLeftPanel.insetBy(dx: 24, dy: 110), withAttributes: [
                .font: UIFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: UIColor(white: 0.2, alpha: 1),
            ])

            ("ペラッ" as NSString).draw(in: midRightPanel.insetBy(dx: 48, dy: 120), withAttributes: [
                .font: UIFont.systemFont(ofSize: 56, weight: .black),
                .foregroundColor: accent,
            ])

            ("\(spec.title) — P.\(pageNumber)" as NSString).draw(
                in: CGRect(x: bottomPanel.minX + 36, y: bottomPanel.minY + 42, width: bottomPanel.width - 72, height: 60),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                    .foregroundColor: UIColor(white: 0.18, alpha: 1),
                ],
            )

            ("左端タップで次のページ（右開き）／中央タップでメニュー表示\n長押しまたはツールバーの虫眼鏡アイコンで拡大ルーペが使えます。" as NSString).draw(
                in: CGRect(x: bottomPanel.minX + 36, y: bottomPanel.minY + 115, width: bottomPanel.width - 72, height: 120),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 20, weight: .regular),
                    .foregroundColor: UIColor(white: 0.35, alpha: 1),
                ],
            )

            ("\(pageNumber)" as NSString).draw(at: CGPoint(x: size.width / 2 - 10, y: contentRect.maxY + 20), withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 20, weight: .medium),
                .foregroundColor: UIColor(white: 0.45, alpha: 1),
            ])
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }

    static func renderWideSpreadPage(spec: SampleSpec, pageNumber: Int) -> Data {
        let accent = color(hex: spec.accentHex)
        let secondary = color(hex: spec.secondaryHex)
        let size = CGSize(width: 1600, height: 1120)
        let renderer = makeRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [secondary.cgColor, accent.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }

            let inner = CGRect(x: 64, y: 64, width: size.width - 128, height: size.height - 128)
            UIColor(white: 1, alpha: 0.14).setFill()
            cg.fill(inner)
            UIColor.white.setStroke()
            cg.setLineWidth(6)
            cg.stroke(inner)

            cg.setStrokeColor(UIColor(white: 1, alpha: 0.35).cgColor)
            cg.setLineDash(phase: 0, lengths: [14, 10])
            cg.setLineWidth(3)
            cg.move(to: CGPoint(x: size.width / 2, y: inner.minY))
            cg.addLine(to: CGPoint(x: size.width / 2, y: inner.maxY))
            cg.strokePath()
            cg.setLineDash(phase: 0, lengths: [])

            ("見開きパノラマページ" as NSString).draw(in: CGRect(x: 160, y: 380, width: 1280, height: 100), withAttributes: [
                .font: UIFont.systemFont(ofSize: 66, weight: .black),
                .foregroundColor: UIColor.white,
            ])

            ("横長の見開き画像は自動で単独全画面表示され、隣のページと潰れません。（P.\(pageNumber)）" as NSString).draw(
                in: CGRect(x: 160, y: 500, width: 1280, height: 120),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 32, weight: .medium),
                    .foregroundColor: UIColor(white: 0.94, alpha: 0.92),
                ],
            )
        }
        return image.jpegData(compressionQuality: 0.86) ?? Data()
    }
}
