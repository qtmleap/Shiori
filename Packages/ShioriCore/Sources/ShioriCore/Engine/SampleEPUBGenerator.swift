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
                    return data.subdata(in: start ..< end)
                },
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
                try addEntry(path: "OEBPS/\(imgFile)", data: imageData, compress: false)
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
            try addEntry(path: "OEBPS/\(xhtmlFile)", data: Data(xhtml.utf8))

            let coverProp = isCover ? " properties=\"cover-image\"" : ""
            manifestLines.append("    <item id=\"img\(pageIndex)\" href=\"\(imgFile)\" media-type=\"image/jpeg\"\(coverProp)/>")
            manifestLines
                .append("    <item id=\"page\(pageIndex)\" href=\"\(xhtmlFile)\" media-type=\"application/xhtml+xml\"/>")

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

    static func color(hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0,
        )
    }
}
