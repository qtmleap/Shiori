import Foundation
import UIKit
import ZIPFoundation

/// Generates standards-compliant Japanese fixed-layout manga EPUBs using `ZIPFoundation` (MIT)
/// so users can immediately test Shiori's bookshelf, spread layout, curl animation,
/// margin auto-crop, magnifying loupe, color filters, and bookmarks out of the box.
public enum SampleEPUBGenerator {
    public struct SampleSpec: Sendable {
        public let fileName: String
        public let title: String
        public let seriesName: String
        public let volumeNumber: Double
        public let author: String
        public let accentHex: UInt32
        public let secondaryHex: UInt32
        public let subtitle: String
        public let pageCount: Int
    }

    public static let defaultSamples: [SampleSpec] = [
        SampleSpec(
            fileName: "sample_shiori_vol1.epub",
            title: "栞の旅路 第1巻",
            seriesName: "栞の旅路",
            volumeNumber: 1,
            author: "汐里 工房",
            accentHex: 0xBF403A,
            secondaryHex: 0x24334A,
            subtitle: "はじまりの本棚",
            pageCount: 10
        ),
        SampleSpec(
            fileName: "sample_shiori_vol2.epub",
            title: "栞の旅路 第2巻",
            seriesName: "栞の旅路",
            volumeNumber: 2,
            author: "汐里 工房",
            accentHex: 0x306B8F,
            secondaryHex: 0x1F3D38,
            subtitle: "夜明けの見開き",
            pageCount: 8
        )
    ]

    public static func generateEPUB(spec: SampleSpec, at destinationURL: URL) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        let archive = try Archive(url: destinationURL, accessMode: .create)

        func addEntry(path: String, data: Data, compress: Bool = true) throws {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: compress ? .deflate : .none,
                provider: { position, size in
                    let start = Int(position)
                    let end = min(start + size, data.count)
                    return data.subdata(in: start..<end)
                }
            )
        }

        // 1. mimetype (must be first and uncompressed per EPUB spec)
        try addEntry(path: "mimetype", data: Data("application/epub+zip".utf8), compress: false)

        // 2. META-INF/container.xml
        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/package.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        try addEntry(path: "META-INF/container.xml", data: Data(containerXML.utf8))

        // 3. Manga pages
        var manifestLines: [String] = []
        var spineLines: [String] = []
        var navItems: [String] = []

        for pageIndex in 0..<spec.pageCount {
            let isCover = (pageIndex == 0)
            let isWideSpread = (pageIndex == spec.pageCount - 2)
            let imgFile = String(format: "images/page_%03d.jpg", pageIndex + 1)
            let xhtmlFile = String(format: "text/page_%03d.xhtml", pageIndex + 1)

            let imageData: Data
            if isCover {
                imageData = renderCoverPage(spec: spec)
            } else if isWideSpread {
                imageData = renderWideSpreadPage(spec: spec, pageNumber: pageIndex + 1)
            } else {
                imageData = renderMangaInteriorPage(spec: spec, pageNumber: pageIndex + 1)
            }

            try addEntry(path: "OEBPS/\(imgFile)", data: imageData, compress: false)

            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja">
            <head>
              <meta charset="UTF-8"/>
              <meta name="viewport" content="width=\(isWideSpread ? 1600 : 900), height=1280"/>
              <title>\(spec.title) - P.\(pageIndex + 1)</title>
            </head>
            <body style="margin:0;padding:0;background:#ffffff;">
              <img src="../\(imgFile)" alt="Page \(pageIndex + 1)" style="width:100%;height:100%;object-fit:contain;"/>
            </body>
            </html>
            """
            try addEntry(path: "OEBPS/\(xhtmlFile)", data: Data(xhtml.utf8))

            let coverProp = isCover ? " properties=\"cover-image\"" : ""
            manifestLines.append("    <item id=\"img\(pageIndex)\" href=\"\(imgFile)\" media-type=\"image/jpeg\"\(coverProp)/>")
            manifestLines.append("    <item id=\"page\(pageIndex)\" href=\"\(xhtmlFile)\" media-type=\"application/xhtml+xml\"/>")

            let spreadProp = isWideSpread ? " properties=\"rendition:page-spread-center\"" : ""
            spineLines.append("    <itemref idref=\"page\(pageIndex)\"\(spreadProp)/>")

            if pageIndex == 0 {
                navItems.append("      <li><a href=\"\(xhtmlFile)\">表紙</a></li>")
            } else if pageIndex == 1 {
                navItems.append("      <li><a href=\"\(xhtmlFile)\">第\(Int(spec.volumeNumber))話 \(spec.subtitle)</a></li>")
            } else if isWideSpread {
                navItems.append("      <li><a href=\"\(xhtmlFile)\">見開きパノラマシーン</a></li>")
            }
        }

        // 4. nav.xhtml
        let navXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="ja">
        <head><meta charset="UTF-8"/><title>目次</title></head>
        <body>
          <nav epub:type="toc">
            <h1>目次</h1>
            <ol>
        \(navItems.joined(separator: "\n"))
            </ol>
          </nav>
        </body>
        </html>
        """
        try addEntry(path: "OEBPS/nav.xhtml", data: Data(navXHTML.utf8))

        // 5. package.opf
        let packageOPF = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId" xml:lang="ja">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="BookId">urn:uuid:\(UUID().uuidString)</dc:identifier>
            <dc:title>\(spec.title)</dc:title>
            <dc:creator>\(spec.author)</dc:creator>
            <dc:language>ja</dc:language>
            <meta property="rendition:layout">pre-paginated</meta>
            <meta property="rendition:spread">landscape</meta>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        \(manifestLines.joined(separator: "\n"))
          </manifest>
          <spine page-progression-direction="rtl">
        \(spineLines.joined(separator: "\n"))
          </spine>
        </package>
        """
        try addEntry(path: "OEBPS/package.opf", data: Data(packageOPF.utf8))
    }

    private static func color(hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    private static func renderCoverPage(spec: SampleSpec) -> Data {
        let accent = color(hex: spec.accentHex)
        let secondary = color(hex: spec.secondaryHex)
        let size = CGSize(width: 900, height: 1280)
        let renderer = UIGraphicsImageRenderer(size: size)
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
            hillPath.addCurve(to: CGPoint(x: 844, y: 980), controlPoint1: CGPoint(x: 320, y: 760), controlPoint2: CGPoint(x: 610, y: 1080))
            hillPath.addLine(to: CGPoint(x: 844, y: 1224))
            hillPath.addLine(to: CGPoint(x: 56, y: 1224))
            hillPath.close()
            accent.withAlphaComponent(0.75).setFill()
            hillPath.fill()

            UIColor(red: 0.96, green: 0.93, blue: 0.87, alpha: 0.96).setFill()
            cg.fill(CGRect(x: 0, y: 1020, width: size.width, height: 170))

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 74, weight: .heavy),
                .foregroundColor: UIColor.white
            ]
            (spec.title as NSString).draw(in: CGRect(x: 110, y: 470, width: 680, height: 180), withAttributes: titleAttrs)

            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 36, weight: .medium),
                .foregroundColor: UIColor(white: 0.94, alpha: 0.9)
            ]
            ("— \(spec.subtitle) —" as NSString).draw(in: CGRect(x: 114, y: 585, width: 660, height: 80), withAttributes: subAttrs)

            let authorAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: secondary
            ]
            ("著：\(spec.author)   |   SHIORI SAMPLE EPUB" as NSString).draw(
                in: CGRect(x: 90, y: 1068, width: 720, height: 60),
                withAttributes: authorAttrs
            )

            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 24, weight: .bold),
                .foregroundColor: accent
            ]
            ("右開き・固定レイアウト EPUB 3.0 サンプル" as NSString).draw(
                in: CGRect(x: 90, y: 1122, width: 720, height: 45),
                withAttributes: badgeAttrs
            )
        }
        return image.jpegData(compressionQuality: 0.86) ?? Data()
    }

    private static func renderMangaInteriorPage(spec: SampleSpec, pageNumber: Int) -> Data {
        let accent = color(hex: spec.accentHex)
        let size = CGSize(width: 900, height: 1280)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext

            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            let marginX: CGFloat = 92
            let marginY: CGFloat = 108
            let contentRect = CGRect(x: marginX, y: marginY, width: size.width - marginX * 2, height: size.height - marginY * 2)

            let topPanel = CGRect(x: contentRect.minX, y: contentRect.minY, width: contentRect.width, height: 340)
            let midRightPanel = CGRect(x: contentRect.midX + 12, y: topPanel.maxY + 26, width: contentRect.width / 2 - 12, height: 340)
            let midLeftPanel = CGRect(x: contentRect.minX, y: topPanel.maxY + 26, width: contentRect.width / 2 - 12, height: 340)
            let bottomPanel = CGRect(x: contentRect.minX, y: midLeftPanel.maxY + 26, width: contentRect.width, height: contentRect.maxY - (midLeftPanel.maxY + 26))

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
                "「お気に入りの\n  ページには\n  栞を挟もう」"
            ][pageNumber % 4]

            (dialogue1 as NSString).draw(in: bubble1.insetBy(dx: 36, dy: 34), withAttributes: [
                .font: UIFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: UIColor(white: 0.1, alpha: 1)
            ])

            let smallNote = "【ルーペ確認用の細かい文字】\nしおり機能・余白トリミング・色調補正・\nページカール演出がすべて動作します。\nJellyfin サーバーともクイックコネクト対応。"
            (smallNote as NSString).draw(in: midLeftPanel.insetBy(dx: 24, dy: 110), withAttributes: [
                .font: UIFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: UIColor(white: 0.2, alpha: 1)
            ])

            ("ペラッ" as NSString).draw(in: midRightPanel.insetBy(dx: 48, dy: 120), withAttributes: [
                .font: UIFont.systemFont(ofSize: 56, weight: .black),
                .foregroundColor: accent
            ])

            ("\(spec.title) — P.\(pageNumber)" as NSString).draw(
                in: CGRect(x: bottomPanel.minX + 36, y: bottomPanel.minY + 42, width: bottomPanel.width - 72, height: 60),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                    .foregroundColor: UIColor(white: 0.18, alpha: 1)
                ]
            )

            ("左端タップで次のページ（右開き）／中央タップでメニュー表示\n長押しまたはツールバーの虫眼鏡アイコンで拡大ルーペが使えます。" as NSString).draw(
                in: CGRect(x: bottomPanel.minX + 36, y: bottomPanel.minY + 115, width: bottomPanel.width - 72, height: 120),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 20, weight: .regular),
                    .foregroundColor: UIColor(white: 0.35, alpha: 1)
                ]
            )

            ("\(pageNumber)" as NSString).draw(at: CGPoint(x: size.width / 2 - 10, y: contentRect.maxY + 20), withAttributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 20, weight: .medium),
                .foregroundColor: UIColor(white: 0.45, alpha: 1)
            ])
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }

    private static func renderWideSpreadPage(spec: SampleSpec, pageNumber: Int) -> Data {
        let accent = color(hex: spec.accentHex)
        let secondary = color(hex: spec.secondaryHex)
        let size = CGSize(width: 1600, height: 1120)
        let renderer = UIGraphicsImageRenderer(size: size)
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
                .foregroundColor: UIColor.white
            ])

            ("横長の見開き画像は自動で単独全画面表示され、隣のページと潰れません。（P.\(pageNumber)）" as NSString).draw(
                in: CGRect(x: 160, y: 500, width: 1280, height: 120),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 32, weight: .medium),
                    .foregroundColor: UIColor(white: 0.94, alpha: 0.92)
                ]
            )
        }
        return image.jpegData(compressionQuality: 0.86) ?? Data()
    }
}
