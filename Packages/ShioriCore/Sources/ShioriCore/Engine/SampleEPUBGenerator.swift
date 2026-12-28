import Foundation
import UIKit

/// Generates standards-compliant Japanese EPUBs using `ZIPFoundation` (MIT) so users can immediately test Shiori out of
/// the box: fixed-layout manga for the bookshelf, spread layout, curl animation, margin auto-crop, magnifying loupe, color
/// filters and bookmarks, and a novel for vertical text, ruby and in-book search.
public enum SampleEPUBGenerator {
    public struct SampleSpec: Sendable {
        public let fileName: String
        public let title: String
        public let seriesName: String
        /// `nil` for a book that is no part of a series.
        public let volumeNumber: Double?
        public let author: String
        public let accentHex: UInt32
        public let secondaryHex: UInt32
        public let subtitle: String
        public let pageCount: Int
        /// The text of a novel; empty for manga.
        var chapters: [SampleNovelChapter] = []

        /// A reflowable novel set in vertical text instead of fixed-layout manga pages.
        public var isVerticalText: Bool {
            !chapters.isEmpty
        }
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
            pageCount: 10,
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
            pageCount: 8,
        ),
        verticalNovel,
    ]

    public static func generateEPUB(spec: SampleSpec, at destinationURL: URL) throws {
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        let writer = try SampleEPUBWriter(url: destinationURL)
        if spec.isVerticalText {
            try writeNovel(spec: spec, to: writer)
        } else {
            try writeManga(spec: spec, to: writer)
        }
    }

    private static func writeManga(spec: SampleSpec, to writer: SampleEPUBWriter) throws {
        var manifestLines: [String] = []
        var spineLines: [String] = []
        var navItems: [String] = []

        for pageIndex in 0 ..< spec.pageCount {
            let isCover = (pageIndex == 0)
            let isWideSpread = (pageIndex == spec.pageCount - 2)
            let imgFile = String(format: "images/page_%03d.jpg", pageIndex + 1)
            let xhtmlFile = String(format: "text/page_%03d.xhtml", pageIndex + 1)

            // Releases each page's bitmap and JPEG before the next one is drawn.
            try autoreleasepool {
                let imageData: Data = if isCover {
                    renderCoverPage(spec: spec)
                } else if isWideSpread {
                    renderWideSpreadPage(spec: spec, pageNumber: pageIndex + 1)
                } else {
                    renderMangaInteriorPage(spec: spec, pageNumber: pageIndex + 1)
                }
                try writer.add(imageData, at: "OEBPS/\(imgFile)", compress: false)
            }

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
            try writer.add(xhtml, at: "OEBPS/\(xhtmlFile)")

            let coverProp = isCover ? " properties=\"cover-image\"" : ""
            manifestLines.append("    <item id=\"img\(pageIndex)\" href=\"\(imgFile)\" media-type=\"image/jpeg\"\(coverProp)/>")
            manifestLines
                .append("    <item id=\"page\(pageIndex)\" href=\"\(xhtmlFile)\" media-type=\"application/xhtml+xml\"/>")

            let spreadProp = isWideSpread ? " properties=\"rendition:page-spread-center\"" : ""
            spineLines.append("    <itemref idref=\"page\(pageIndex)\"\(spreadProp)/>")

            if pageIndex == 0 {
                navItems.append("      <li><a href=\"\(xhtmlFile)\">表紙</a></li>")
            } else if pageIndex == 1 {
                navItems.append("      <li><a href=\"\(xhtmlFile)\">第\(Int(spec.volumeNumber ?? 1))話 \(spec.subtitle)</a></li>")
            } else if isWideSpread {
                navItems.append("      <li><a href=\"\(xhtmlFile)\">見開きパノラマシーン</a></li>")
            }
        }

        try writer.finish(
            spec: spec,
            metadata: """
                <meta property="rendition:layout">pre-paginated</meta>
                <meta property="rendition:spread">landscape</meta>
            """,
            manifest: manifestLines,
            spine: spineLines,
            navigation: navItems,
        )
    }

    static func color(hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0,
        )
    }
}
