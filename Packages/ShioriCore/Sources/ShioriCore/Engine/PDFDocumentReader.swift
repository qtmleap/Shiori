import Foundation
import PDFKit
import UIKit

/// Reads and renders a PDF file through `PDFKit`.
///
/// `PDFDocument` is not thread-safe, so every access goes through a pool that hands each handle to one caller at a time.
/// All handles share one mapping of the file, which stays readable after the file was replaced or deleted.
final class PDFDocumentReader: @unchecked Sendable {
    /// Longest side of a rendered page in pixels. A page has no resolution of its own that would limit it.
    static let maxPixelDimension: CGFloat = 4096
    /// The page count is whatever the file declares.
    private static let maxPageCount = 50_000
    private static let displayBox = PDFDisplayBox.cropBox

    let pageCount: Int
    private let pool: DocumentHandlePool<PDFDocument>

    /// Throws `EPUBParserError` for damaged, password-protected and empty files.
    init(url: URL) throws {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let document = PDFDocument(data: data) else { throw EPUBParserError.unreadablePDF }
        guard !document.isLocked else { throw EPUBParserError.passwordProtectedPDF }
        guard document.pageCount > 0 else { throw EPUBParserError.emptyBook }
        guard document.pageCount <= Self.maxPageCount else { throw EPUBParserError.unreadablePDF }
        pageCount = document.pageCount
        pool = DocumentHandlePool(primary: document, maxCount: 2) { PDFDocument(data: data) }
    }

    /// Goes by the content: downloads are always stored as `<id>.epub`.
    static func isPDF(at url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 1024) else { return false }
        // Readers accept some bytes before the header. A ZIP archive may hold a PDF there, uncompressed.
        return !head.starts(with: Data("PK".utf8)) && head.range(of: Data("%PDF-".utf8)) != nil
    }

    // MARK: - Contents

    var metadata: EPUBMetadata {
        pool.withHandle(isForeground: true) { document in
            func text(_ attribute: PDFDocumentAttribute) -> String? {
                let value = (document.documentAttributes?[attribute] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return value?.isEmpty == false ? value : nil
            }
            return EPUBMetadata(
                title: text(.titleAttribute),
                author: text(.authorAttribute),
                pageProgressionDirection: Self.isRightToLeft(document) ? .rtl : nil,
                isFixedLayout: true,
            )
        }
    }

    /// Size of each page as displayed, in points; `nil` for pages that cannot be read.
    func pageSizes() -> [CGSize?] {
        pool.withHandle(isForeground: true) { document in
            (0 ..< pageCount).map { index in
                autoreleasepool { document.page(at: index).flatMap(Self.displaySize) }
            }
        }
    }

    /// `/ViewerPreferences << /Direction /R2L >>`. The opposite is the default of the format and says nothing.
    private static func isRightToLeft(_ document: PDFDocument) -> Bool {
        var preferences: CGPDFDictionaryRef?
        var direction: UnsafePointer<CChar>?
        guard let catalog = document.documentRef?.catalog,
              CGPDFDictionaryGetDictionary(catalog, "ViewerPreferences", &preferences), let preferences,
              CGPDFDictionaryGetName(preferences, "Direction", &direction), let direction else { return false }
        return String(cString: direction) == "R2L"
    }

    private static func displaySize(of page: PDFPage) -> CGSize? {
        let size = page.bounds(for: displayBox).size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    // MARK: - Rendering

    /// Renders a page on white paper, its longest side `maxPixelDimension` pixels long (at most 4096). Blocking; returns
    /// `nil` when the page cannot be read or the task is cancelled before it is drawn.
    func renderPage(at index: Int, maxPixelDimension: CGFloat, isForeground: Bool) -> UIImage? {
        pool.withHandle(isForeground: isForeground) { document in
            autoreleasepool {
                guard !Task.isCancelled, let page = document.page(at: index),
                      let size = Self.displaySize(of: page) else { return nil }
                let longestSide = min(max(maxPixelDimension, 1), Self.maxPixelDimension)
                let scale = longestSide / max(size.width, size.height)
                let width = max(1, Int((size.width * scale).rounded()))
                let height = max(1, Int((size.height * scale).rounded()))
                guard let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
                ) else { return nil }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.interpolationQuality = .high
                context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
                page.draw(with: Self.displayBox, to: context)
                return context.makeImage().map { UIImage(cgImage: $0) }
            }
        }
    }
}

extension EPUBParser {
    /// Presents every page of a PDF as an image page. Opening one is fast, so its structure is not cached on disk.
    static func openPDF(url: URL) throws -> EPUBDocument {
        let reader = try PDFDocumentReader(url: url)
        var aspectRatios: [Int: CGFloat] = [:]
        for (index, size) in reader.pageSizes().enumerated() {
            if let size {
                aspectRatios[index] = size.width / size.height
            }
        }
        return EPUBDocument(
            url: url,
            source: .pdf(reader),
            metadata: reader.metadata,
            pages: (0 ..< reader.pageCount).map { index in
                EPUBPage(id: index, content: .image(archivePath: "pdf-page-\(index + 1)"), sourceHref: nil, spreadHint: nil)
            },
            toc: [],
            coverPageIndex: 0,
            wideIndices: Set(aspectRatios.filter { $0.value > EPUBDocument.wideAspectThreshold }.keys),
            aspectRatios: aspectRatios,
        )
    }
}
